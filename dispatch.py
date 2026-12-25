"""One 5-minute dispatch interval: energy + contingency raise, co-optimised.

Pyomo port of dispatch.mod.

    pip install pyomo highspy
    python dispatch.py
    python dispatch.py --demand NSW=920 --solver glpk
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass, field, replace

import pyomo.environ as pyo

# Violation prices: must exceed any bid; their ordering decides what breaks first.
VP_BALANCE = 1_000_000
VP_RAMP = 500_000
VP_RAISE = 100_000


@dataclass(frozen=True)
class Unit:
    region: str
    avail: float                       # MW available now
    init: float                        # MW at start of interval (telemetry)
    ramp: float                        # MW per 5 min, up or down
    raise_max: float                   # MW raise capability
    raise_price: float                 # $/MW
    bands: tuple[tuple[float, float], ...]  # (MW, $/MWh), non-decreasing price

    def __post_init__(self):
        prices = [p for _, p in self.bands]
        if prices != sorted(prices):
            raise ValueError("band prices must be non-decreasing")


@dataclass(frozen=True)
class Link:
    from_region: str
    to_region: str
    limit: float                       # MW, both directions


@dataclass(frozen=True)
class Case:
    demand: dict[str, float]
    units: dict[str, Unit]
    links: dict[str, Link]


@dataclass(frozen=True)
class Result:
    cost: float
    gen: dict[str, float]
    raise_mw: dict[str, float]
    flow: dict[str, float]
    price: dict[str, float]            # $/MWh, dual of regional balance
    violations: dict[str, float] = field(default_factory=dict)


SAMPLE = Case(
    demand={"NSW": 820, "VIC": 350},
    units={
        "COAL": Unit("NSW", 500, 480, 20, 30, 5, ((300, 20), (200, 45))),
        "GAS": Unit("NSW", 400, 200, 60, 200, 8, ((150, 90), (250, 140))),
        "WIND": Unit("VIC", 400, 380, 400, 0, 0, ((400, 0),)),
        "HYDRO": Unit("VIC", 300, 100, 150, 200, 3, ((100, 60), (200, 110))),
        "BATT": Unit("VIC", 150, 0, 150, 150, 1, ((50, 120), (100, 300))),
    },
    links={"VIC_NSW": Link("VIC", "NSW", 200)},
)


def build(case: Case) -> pyo.ConcreteModel:
    units, links = case.units, case.links
    m = pyo.ConcreteModel("dispatch")

    m.R = pyo.Set(initialize=list(case.demand))
    m.U = pyo.Set(initialize=list(units))
    m.L = pyo.Set(initialize=list(links))
    m.UB = pyo.Set(
        dimen=2, initialize=[(u, b) for u in units for b in range(len(units[u].bands))]
    )

    m.x = pyo.Var(m.UB, bounds=lambda m, u, b: (0, units[u].bands[b][0]))
    m.gen = pyo.Var(m.U, domain=pyo.NonNegativeReals)
    m.raise_mw = pyo.Var(m.U, bounds=lambda m, u: (0, units[u].raise_max))
    m.flow = pyo.Var(m.L, bounds=lambda m, l: (-links[l].limit, links[l].limit))
    m.short = pyo.Var(m.R, domain=pyo.NonNegativeReals)
    m.spill = pyo.Var(m.R, domain=pyo.NonNegativeReals)
    m.v_ramp = pyo.Var(m.U, domain=pyo.NonNegativeReals)
    m.v_raise = pyo.Var(domain=pyo.NonNegativeReals)

    m.cost = pyo.Objective(
        sense=pyo.minimize,
        expr=sum(units[u].bands[b][1] * m.x[u, b] for u, b in m.UB)
        + sum(units[u].raise_price * m.raise_mw[u] for u in m.U)
        + VP_BALANCE * sum(m.short[r] + m.spill[r] for r in m.R)
        + VP_RAMP * sum(m.v_ramp[u] for u in m.U)
        + VP_RAISE * m.v_raise,
    )

    @m.Constraint(m.U)
    def total(m, u):
        return m.gen[u] == sum(m.x[u, b] for b in range(len(units[u].bands)))

    @m.Constraint(m.R)
    def balance(m, r):
        return (
            sum(m.gen[u] for u in m.U if units[u].region == r)
            + sum(m.flow[l] for l in m.L if links[l].to_region == r)
            - sum(m.flow[l] for l in m.L if links[l].from_region == r)
            + m.short[r] - m.spill[r]
            == case.demand[r]
        )

    @m.Constraint(m.U)
    def ramp_up(m, u):
        return m.gen[u] - m.v_ramp[u] <= units[u].init + units[u].ramp

    @m.Constraint(m.U)
    def ramp_dn(m, u):
        return m.gen[u] + m.v_ramp[u] >= units[u].init - units[u].ramp

    @m.Constraint(m.U)
    def headroom(m, u):
        """Energy and raise share capacity: this is the co-optimisation."""
        return m.gen[u] + m.raise_mw[u] <= units[u].avail

    @m.Constraint(m.U)
    def n_minus_1(m, u):
        """Survive losing any one unit using raise from the others."""
        return sum(m.raise_mw[k] for k in m.U if k != u) + m.v_raise >= m.gen[u]

    m.dual = pyo.Suffix(direction=pyo.Suffix.IMPORT)
    return m


def solve(case: Case, solver: str = "appsi_highs") -> Result:
    m = build(case)
    res = pyo.SolverFactory(solver).solve(m)
    pyo.assert_optimal_termination(res)

    def values(var):
        # Rounding hides solver tolerance noise; + 0.0 turns -0.0 into 0.0.
        return {k: round(pyo.value(var[k]), 6) + 0.0 for k in var}

    return Result(
        cost=pyo.value(m.cost),
        gen=values(m.gen),
        raise_mw=values(m.raise_mw),
        flow=values(m.flow),
        price={r: m.dual[m.balance[r]] for r in m.R},
        violations={
            "short": sum(values(m.short).values()),
            "spill": sum(values(m.spill).values()),
            "ramp": sum(values(m.v_ramp).values()),
            "raise": pyo.value(m.v_raise),
        },
    )


def report(case: Case, r: Result) -> None:
    print(f"{'unit':<8}{'MW':>9}{'raise':>9}")
    for u in case.units:
        print(f"{u:<8}{r.gen[u]:>9.1f}{r.raise_mw[u]:>9.1f}")
    print(f"\n{'region':<8}{'$/MWh':>12}")
    for k, p in r.price.items():
        print(f"{k:<8}{p:>12.2f}")
    for l, f in r.flow.items():
        print(f"\nflow {l}: {f:.1f} MW (limit {case.links[l].limit:.0f})")
    print("violations: " + "  ".join(f"{k} {v:.1f}" for k, v in r.violations.items()))
    print(f"objective: {r.cost:,.2f}")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--demand", nargs="*", default=[], metavar="REGION=MW")
    ap.add_argument("--solver", default="appsi_highs", help="e.g. appsi_highs, glpk")
    args = ap.parse_args()

    demand = dict(SAMPLE.demand)
    for item in args.demand:
        region, _, mw = item.partition("=")
        if region not in demand:
            ap.error(f"unknown region {region!r}; expected one of {list(demand)}")
        try:
            demand[region] = float(mw)
        except ValueError:
            ap.error(f"bad demand {item!r}; expected REGION=MW")

    case = replace(SAMPLE, demand=demand)
    report(case, solve(case, args.solver))


if __name__ == "__main__":
    main()
