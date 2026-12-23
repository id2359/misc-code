#!/usr/bin/env python3
"""Ocean heat sink lab: Python equivalent of the Scilab lab and PDF.

Models
------
1. One-box temperature response to a step in radiative forcing.
2. Coupled surface and deep-ocean thermal reservoirs.
3. Two-layer thermal model driven by a toy carbon cycle under four
   emissions scenarios, all starting from an identical synthetic history.

Dependencies: numpy, matplotlib (only needed for plotting).
Install: python3 -m pip install numpy matplotlib
Run:     python3 ocean_heat_sink_lab.py
Headless: python3 ocean_heat_sink_lab.py --no-show --save-dir results

These are global-mean teaching models, not calibrated climate forecasts.
Time is in years; heat flux is in W/m^2 of Earth's total surface area;
effective heat capacity is in W yr/m^2/K. Temperature is an anomaly
relative to the model's preindustrial baseline (K or degrees Celsius).
CO2 concentrations are in ppm; emissions are in GtCO2/year, NOT GtC/year.
"""

from __future__ import annotations

import argparse
import csv
from dataclasses import dataclass, replace
from enum import IntEnum
from pathlib import Path
from typing import Callable

import numpy as np


@dataclass(frozen=True)
class Parameters:
    cs: float = 7.0       # effective surface heat capacity
    cd: float = 100.0     # effective deep-ocean heat capacity
    feedback: float = 1.3 # radiative restoring coefficient (lambda)
    gamma: float = 0.7    # upper/deep heat exchange coefficient
    fstep: float = 3.9    # permanent radiative forcing step
    co2_pre: float = 278.0
    ppm_mass: float = 7.8 # GtCO2 per ppm
    fperm: float = 0.25   # persistent fraction in the toy carbon model
    tau_c: float = 70.0   # decay of the remaining atmospheric excess (yr)
    e_ref: float = 40.0   # reference emissions (GtCO2/yr)
    history: float = 150.0
    phaseout: float = 30.0


class Scenario(IntEnum):
    HISTORY = 0
    CONTINUE = 1
    PHASEOUT = 2
    ZERO_NOW = 3
    FIXED_CO2 = 4


FUTURES = (
    Scenario.CONTINUE,
    Scenario.PHASEOUT,
    Scenario.ZERO_NOW,
    Scenario.FIXED_CO2,
)
COLORS = ("#b7503e", "#c18936", "#288b75", "#347da5")


def scenario_names(p: Parameters) -> tuple[str, ...]:
    return (
        "Continued emissions",
        f"{p.phaseout:g}-year phaseout",
        "Immediate zero",
        "Fixed concentration",
    )


def time_grid(start: float, end: float, dt: float) -> np.ndarray:
    """Include both endpoints even if the nominal step does not divide exactly."""
    return np.linspace(start, end, int(np.ceil((end - start) / dt)) + 1)


def rk4(
    rhs: Callable[[float, np.ndarray], np.ndarray],
    t: np.ndarray,
    x0: np.ndarray | list[float],
) -> np.ndarray:
    """Classical fourth-order Runge-Kutta; one state per row, one time per column.

    dx/dt = rhs(t, x); no black-box ODE solver required.
    """
    x = np.asarray(x0, dtype=float)
    y = np.empty((x.size, t.size))
    y[:, 0] = x
    for k, h in enumerate(np.diff(t)):
        x = y[:, k]
        k1 = rhs(t[k], x)
        k2 = rhs(t[k] + h / 2, x + h * k1 / 2)
        k3 = rhs(t[k] + h / 2, x + h * k2 / 2)
        k4 = rhs(t[k] + h, x + h * k3)
        y[:, k + 1] = x + h * (k1 + 2 * k2 + 2 * k3 + k4) / 6
    return y


# -------- Model 1: one thermal reservoir --------
def one_box(t: float, x: np.ndarray, p: Parameters) -> np.ndarray:
    # Cs*dT/dt = F - lambda*T
    return np.array([(p.fstep - p.feedback * x[0]) / p.cs])


def one_box_exact(t: np.ndarray, p: Parameters) -> np.ndarray:
    return (p.fstep / p.feedback) * (1 - np.exp(-t * p.feedback / p.cs))


# -------- Model 2: two thermal reservoirs --------
def thermal_rhs(ts: float, td: float, forcing: float, p: Parameters) -> np.ndarray:
    # J is the net downward heat flux (positive into the deep ocean).
    j = p.gamma * (ts - td)
    return np.array([
        (forcing - p.feedback * ts - j) / p.cs,
        j / p.cd,
    ])


def two_box(t: float, x: np.ndarray, p: Parameters) -> np.ndarray:
    return thermal_rhs(x[0], x[1], p.fstep, p)


def thermal_matrix(p: Parameters) -> np.ndarray:
    # dx/dt = A*x + [F/Cs, 0]; eigenvalues are inverse decay time scales.
    return np.array([
        [-(p.feedback + p.gamma) / p.cs, p.gamma / p.cs],
        [p.gamma / p.cd, -p.gamma / p.cd],
    ])


def thermal_time_constants(p: Parameters) -> np.ndarray:
    rates = np.linalg.eigvals(thermal_matrix(p)).real
    values = [-1 / v if v < -1e-15 else np.inf for v in rates]
    return np.sort(values)


# -------- Model 3: toy carbon cycle coupled to thermal reservoirs --------
# State: [persistent CO2 excess P, decaying CO2 excess D, Ts, Td].
# Both carbon pools are ppm-equivalents of atmospheric CO2, NOT ocean stocks.
# dP/dt = fperm*E/ppm_mass
# dD/dt = (1-fperm)*E/ppm_mass - D/tau_c
# F = 5.35*ln(CO2/CO2_pre), where CO2 = CO2_pre + P + D.

def emissions(t: float, x: np.ndarray, p: Parameters, scenario: Scenario) -> float:
    if scenario == Scenario.HISTORY:
        return p.e_ref * np.clip((t + p.history) / p.history, 0.0, 1.0)
    if scenario == Scenario.CONTINUE:
        return p.e_ref
    if scenario == Scenario.PHASEOUT:
        return p.e_ref * max(0.0, 1.0 - t / p.phaseout)
    if scenario == Scenario.ZERO_NOW:
        return 0.0
    if scenario == Scenario.FIXED_CO2:
        # Exactly balance this simplified model's natural carbon removal:
        # d(P+D)/dt = E/ppm_mass - D/tau_c = 0.
        return p.ppm_mass * x[1] / p.tau_c
    raise ValueError(f"Unknown scenario: {scenario}")


def co2_forcing(concentration: np.ndarray | float, p: Parameters):
    return 5.35 * np.log(concentration / p.co2_pre)


def coupled(t: float, x: np.ndarray, p: Parameters, scenario: Scenario) -> np.ndarray:
    e = emissions(t, x, p, scenario)
    forcing = co2_forcing(p.co2_pre + x[0] + x[1], p)
    dts, dtd = thermal_rhs(x[2], x[3], forcing, p)
    return np.array([
        p.fperm * e / p.ppm_mass,
        (1 - p.fperm) * e / p.ppm_mass - x[1] / p.tau_c,
        dts,
        dtd,
    ])


def simulate(p: Parameters, dt: float = 0.1) -> dict:
    t = time_grid(0, 500, dt)
    one = rk4(lambda tt, x: one_box(tt, x, p), t, [0.0])[0]
    two = rk4(lambda tt, x: two_box(tt, x, p), t, [0.0, 0.0])
    j_step = p.gamma * (two[0] - two[1])
    n_step = p.fstep - p.feedback * two[0]

    # A synthetic prehistory, NOT observed atmospheric CO2 or temperature.
    history_t = time_grid(-p.history, 0, dt)
    hist = rk4(
        lambda tt, x: coupled(tt, x, p, Scenario.HISTORY),
        history_t, [0.0, 0.0, 0.0, 0.0],
    )
    xnow = hist[:, -1]

    tf = time_grid(0, 300, dt)
    states = np.stack([
        rk4(lambda tt, x, s=s: coupled(tt, x, p, s), tf, xnow)
        for s in FUTURES
    ])
    # states[scenario, state, time]
    co2 = p.co2_pre + states[:, 0, :] + states[:, 1, :]
    ts, td = states[:, 2, :], states[:, 3, :]
    e = np.array([
        [emissions(tt, states[i, :, k], p, s) for k, tt in enumerate(tf)]
        for i, s in enumerate(FUTURES)
    ])
    forcing = co2_forcing(co2, p)
    j = p.gamma * (ts - td)
    n = forcing - p.feedback * ts
    return {
        "t": t, "one": one, "two": two, "j_step": j_step, "n_step": n_step,
        "tf": tf, "states": states, "xnow": xnow,
        "co2": co2, "ts": ts, "td": td, "emissions": e,
        "forcing": forcing, "j": j, "n": n,
    }


def self_tests(p: Parameters, r: dict) -> None:
    """Check numerical solution, energy conservation, and scenario invariants."""
    for key, value in r.items():
        if isinstance(value, np.ndarray):
            assert np.all(np.isfinite(value)), f"Nonfinite result: {key}"

    error = np.max(np.abs(r["one"] - one_box_exact(r["t"], p)))
    np.testing.assert_allclose(
        r["one"], one_box_exact(r["t"], p), rtol=1e-5, atol=1e-5,
        err_msg="One-box RK4 versus exact solution (try smaller --dt)",
    )
    state = np.array([1.5, 0.4])
    dx = two_box(0, state, p)
    # Internal heat exchange cancels from the total-energy equation.
    np.testing.assert_allclose(
        p.cs * dx[0] + p.cd * dx[1], p.fstep - p.feedback * state[0],
        atol=1e-10,
    )
    teq = p.fstep / p.feedback
    np.testing.assert_allclose(two_box(0, np.array([teq, teq]), p), 0, atol=1e-10)

    np.testing.assert_allclose(r["states"][:, :, 0], np.tile(r["xnow"], (4, 1)))
    np.testing.assert_allclose(r["co2"][3], r["co2"][3, 0], atol=1e-7, rtol=0)
    np.testing.assert_allclose(r["emissions"][2], 0, atol=1e-10)
    assert r["co2"][2, -1] <= r["co2"][2, 0] + 1e-9
    assert r["co2"][0, -1] >= r["co2"][2, -1] - 1e-9

    # At every instant, thermal energy tendency equals external imbalance.
    forcing = r["forcing"]
    dts = (forcing - p.feedback * r["ts"] - r["j"]) / p.cs
    dtd = r["j"] / p.cd
    np.testing.assert_allclose(p.cs * dts + p.cd * dtd, r["n"], atol=1e-10)
    print(f"All self-tests passed; maximum one-box analytic error = {error:.3g} C")


def print_results(p: Parameters, r: dict) -> None:
    tau_fast, tau_slow = thermal_time_constants(p)
    print("\nOCEAN HEAT SINK LAB (toy model, NOT a forecast)")
    print(f"Equilibrium step warming = {p.fstep / p.feedback:.3f} C")
    print(f"One-box time constant = {p.cs / p.feedback:.2f} years")
    print(f"Two-box time constants = {tau_fast:.2f}, {tau_slow:.2f} years")
    print("\nYear    one-box     surface        deep       J (W/m^2)")
    for yr in (0, 5, 20, 50, 100, 200, 500):
        vals = [
            np.interp(yr, r["t"], a)
            for a in (r["one"], r["two"][0], r["two"][1], r["j_step"])
        ]
        print(f"{yr:4d}" + "".join(f"{v:12.3f}" for v in vals))

    print(
        f"\nSynthetic initial state: CO2={r['co2'][0, 0]:.2f} ppm, "
        f"Ts={r['ts'][0, 0]:.3f} C, Td={r['td'][0, 0]:.3f} C"
    )
    print("\nSurface temperatures (C relative to preindustrial)")
    print("Year      continued      phaseout      zero now      fixed CO2")
    for yr in (0, 20, 50, 100, 200, 300):
        vals = [np.interp(yr, r["tf"], a) for a in r["ts"]]
        print(f"{yr:4d}" + "".join(f"{v:14.3f}" for v in vals))
    print()


def write_csv_files(r: dict, out: Path, p: Parameters) -> None:
    out.mkdir(parents=True, exist_ok=True)
    np.savetxt(
        out / "thermal_step.csv",
        np.column_stack([r["t"], r["one"], r["two"].T, r["j_step"], r["n_step"]]),
        delimiter=",", comments="",
        header="year,one_box_C,surface_C,deep_C,downward_flux_W_m2,net_heat_W_m2",
    )
    with (out / "emissions_scenarios.csv").open("w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["scenario", "year", "emissions_GtCO2_yr", "CO2_ppm",
                    "forcing_W_m2", "surface_C", "deep_C",
                    "downward_flux_W_m2", "net_heat_W_m2"])
        keys = ["emissions", "co2", "forcing", "ts", "td", "j", "n"]
        for i, name in enumerate(scenario_names(p)):
            w.writerows(
                [name, t] + [r[key][i, k] for key in keys]
                for k, t in enumerate(r["tf"])
            )


def plot_results(p: Parameters, r: dict, save_dir: Path | None, show: bool) -> None:
    if not show:
        import matplotlib
        matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    fig1, axes = plt.subplots(2, 1, figsize=(10, 7), layout="constrained")
    ax = axes[0]
    ax.plot(r["t"], r["one"], label="One-box surface")
    ax.plot(r["t"], r["two"][0], label="Two-box surface")
    ax.plot(r["t"], r["two"][1], label="Deep ocean")
    ax.axhline(p.fstep / p.feedback, color="gray", ls="--", label="Equilibrium")
    ax.set(title="Temperature response to permanent forcing step",
           xlabel="Years", ylabel="Temperature anomaly (C)")
    ax.legend()
    ax = axes[1]
    ax.plot(r["t"], r["j_step"], label="Downward heat flux J")
    ax.plot(r["t"], r["n_step"], label="Net heat accumulation N")
    ax.set(title="Heat flux and planetary energy imbalance",
           xlabel="Years", ylabel="W/m²")
    ax.legend()

    fig2, axs = plt.subplots(2, 2, figsize=(12, 8), layout="constrained")
    labels = scenario_names(p)
    for ax, key, title, unit in zip(
        axs.flat,
        ("emissions", "co2", "ts", "td"),
        ("CO2 emissions", "Atmospheric CO2", "Surface temperature", "Deep ocean temperature"),
        ("GtCO2/yr", "ppm", "Temperature anomaly (C)", "Temperature anomaly (C)"),
    ):
        for i, name in enumerate(labels):
            ax.plot(r["tf"], r[key][i], color=COLORS[i], label=name)
        ax.set(title=title, xlabel="Years", ylabel=unit)
        ax.legend(fontsize=8)
    fig2.suptitle("Coupled carbon-temperature model (illustrative scenarios)")

    fig3, axs = plt.subplots(2, 1, figsize=(10, 7), layout="constrained")
    for ax, key, title in zip(
        axs, ("j", "n"), ("Downward ocean heat flux J", "Planetary energy imbalance N"),
    ):
        for i, name in enumerate(labels):
            ax.plot(r["tf"], r[key][i], color=COLORS[i], label=name)
        ax.axhline(0, color="gray", ls=":", lw=1)
        ax.set(title=title, xlabel="Years", ylabel="W/m²")
        ax.legend(fontsize=8)
    for fig in (fig1, fig2, fig3):
        for ax in fig.axes:
            ax.grid(alpha=0.2)
    if save_dir:
        save_dir.mkdir(parents=True, exist_ok=True)
        for fig, name in zip(
            (fig1, fig2, fig3),
            ("thermal_step.png", "emissions_scenarios.png", "heat_flux.png"),
        ):
            fig.savefig(save_dir / name, dpi=160)
    if show:
        plt.show()
    else:
        plt.close("all")


def main() -> None:
    defaults = Parameters()
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--no-show", action="store_true", help="Do not open plot windows")
    parser.add_argument("--save-dir", type=Path, help="Save PNG plots and CSV data")
    parser.add_argument("--dt", type=float, default=0.1, help="RK4 nominal step, years")
    parser.add_argument("--surface-capacity", type=float, default=defaults.cs)
    parser.add_argument("--deep-capacity", type=float, default=defaults.cd)
    parser.add_argument("--gamma", type=float, default=defaults.gamma)
    parser.add_argument("--feedback", type=float, default=defaults.feedback)
    parser.add_argument("--phaseout-years", type=float, default=defaults.phaseout)
    parser.add_argument("--carbon-timescale", type=float, default=defaults.tau_c)
    parser.add_argument("--permanent-fraction", type=float, default=defaults.fperm)
    args = parser.parse_args()

    p = replace(defaults, cs=args.surface_capacity, cd=args.deep_capacity,
                gamma=args.gamma, feedback=args.feedback, phaseout=args.phaseout_years,
                tau_c=args.carbon_timescale, fperm=args.permanent_fraction)
    if not all(np.isfinite([args.dt, p.cs, p.cd, p.gamma, p.feedback,
                            p.phaseout, p.tau_c, p.fperm])):
        parser.error("All parameters must be finite")
    if min(args.dt, p.cs, p.cd, p.feedback, p.phaseout, p.tau_c) <= 0:
        parser.error("Time steps, capacities, feedback and timescales must be positive")
    if not 0 <= p.fperm <= 1 or p.gamma < 0:
        parser.error("Permanent fraction must be in [0,1] and gamma >= 0")
    if args.dt > min(p.cs / (p.feedback + p.gamma), p.cd / max(p.gamma, 1e-30),
                     p.tau_c) / 2:
        parser.error("Reduce --dt for the shortest model time scale")

    r = simulate(p, args.dt)
    print_results(p, r)
    self_tests(p, r)
    if args.save_dir:
        write_csv_files(r, args.save_dir, p)
    if not args.no_show or args.save_dir:
        plot_results(p, r, args.save_dir, not args.no_show)
    if args.save_dir:
        print(f"Saved plots and numerical CSV data in {args.save_dir.resolve()}")


if __name__ == "__main__":
    main()
