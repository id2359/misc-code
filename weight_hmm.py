#!/usr/bin/env python3
"""Hidden Markov model for weight time series.

Reads weight measurements from a CSV — either a two-column CSV with a
``timestamp,weight`` header or a headerless three-column log CSV of the form
``timestamp,category,value`` (filtering to ``Weight`` rows) — and fits a
Gaussian hidden Markov model to the *daily rate of weight change*. The hidden
states are weight regimes (e.g. losing / stable / gaining): the model learns
each regime's mean daily change, its variability, and how regimes follow each
other, then decodes the most likely regime for every day with the Viterbi
algorithm.

Everything is implemented from scratch in NumPy (Baum-Welch + Viterbi), so
there are no dependencies beyond NumPy. No hmmlearn needed.

Usage:
    python3 weight_hmm.py --csv my_weights.csv [--states 3] [--seed 0]
    python3 weight_hmm.py --demo            # build a sample CSV and fit it

Supported CSV formats:
    1) Header with ``timestamp`` and ``weight`` columns:
        timestamp,weight
        2026-06-01T07:30:00,85.2
        2026-06-02T07:28:00,85.0
    2) Three-column log CSV (header optional), keeping only ``Weight`` rows:
        1779923631930,Weight,98.1
        1780013079839,Weight,97.8

Timestamps may be ISO-8601 strings (parsed with datetime.fromisoformat) or
Unix epoch timestamps in seconds or milliseconds. Rows need not be daily or
evenly spaced: the observation for a row is (weight change since the previous
row) / (days elapsed), so gaps are handled by normalising to a per-day rate.
"""

import argparse
import bisect
import csv
import sys
from datetime import datetime, timedelta

import numpy as np

# ---------------------------------------------------------------------------
# Data loading
# ---------------------------------------------------------------------------


def parse_timestamp(ts):
    """Parse an ISO-8601 string or a Unix epoch timestamp (seconds or ms)."""
    ts = ts.strip()
    try:
        return datetime.fromisoformat(ts)
    except ValueError:
        val = float(ts)
        if abs(val) >= 1e11:  # epoch milliseconds
            val /= 1000.0
        return datetime.fromtimestamp(val)


def load_csv(path):
    """Return (times, weights): sorted arrays of datetimes and floats.

    Supports both:
    - CSV with a header row containing 'timestamp' and 'weight' columns
    - 3-column log CSV with 'timestamp,category,value' rows (keeping only
      rows where category is 'Weight', case-insensitive).
    """
    times, weights = [], []
    with open(path, newline="") as f:
        rows = [r for r in csv.reader(f) if any(cell.strip() for cell in r)]
    if not rows:
        raise ValueError(f"{path}: CSV file is empty")

    header_map = {c.strip().lower(): i for i, c in enumerate(rows[0])}
    if "timestamp" in header_map and "weight" in header_map:
        ts_idx = header_map["timestamp"]
        w_idx = header_map["weight"]
        for row in rows[1:]:
            if len(row) <= max(ts_idx, w_idx):
                continue
            ts = row[ts_idx].strip()
            w = row[w_idx].strip()
            if not ts or not w:
                continue
            times.append(parse_timestamp(ts))
            weights.append(float(w))
    elif len(rows[0]) >= 3:
        for row in rows:
            if len(row) < 3:
                continue
            if row[1].strip().lower() != "weight":
                continue
            ts = row[0].strip()
            w = row[2].strip()
            if not ts or not w:
                continue
            times.append(parse_timestamp(ts))
            weights.append(float(w))
    else:
        raise ValueError(
            f"{path}: expected columns 'timestamp' and 'weight', "
            f"or 3-column 'timestamp,category,value' rows; got {rows[0]}"
        )

    if not times:
        raise ValueError(f"{path}: no weight rows found")

    order = np.argsort([t.timestamp() for t in times])
    return (
        np.array([times[i] for i in order], dtype=object),
        np.array([weights[i] for i in order], dtype=float),
    )


def daily_changes(times, weights):
    """Per-day rate of weight change.

    Returns (obs_times, x): x[i] is the kg/day change between row i and
    row i+1, dated at the later row. Zero-length gaps are dropped.
    """
    obs_times, x = [], []
    for i in range(1, len(times)):
        days = (times[i] - times[i - 1]).total_seconds() / 86400.0
        if days <= 0:
            continue
        obs_times.append(times[i])
        x.append((weights[i] - weights[i - 1]) / days)
    return np.array(obs_times, dtype=object), np.array(x, dtype=float)


# ---------------------------------------------------------------------------
# Gaussian HMM (Baum-Welch + Viterbi), from scratch
# ---------------------------------------------------------------------------


class GaussianHMM:
    def __init__(self, n_states, seed=0):
        self.k = n_states
        self.rng = np.random.default_rng(seed)

    # -- emission density ---------------------------------------------------
    def _log_emission(self, x):
        # log N(x | mu_j, var_j) for each state j; shape (T, K)
        var = np.maximum(self.var, 1e-8)
        return (
            -0.5 * np.log(2 * np.pi * var)
            - 0.5 * ((x[:, None] - self.mu[None, :]) ** 2) / var
        )

    # -- forward-backward (scaled, Rabiner) ---------------------------------
    def _forward(self, log_b):
        T = log_b.shape[0]
        alpha = np.zeros((T, self.k))
        scale = np.zeros(T)
        alpha[0] = self.pi * np.exp(log_b[0])
        scale[0] = alpha[0].sum()
        alpha[0] /= scale[0]
        for t in range(1, T):
            alpha[t] = (alpha[t - 1] @ self.A) * np.exp(log_b[t])
            scale[t] = alpha[t].sum()
            alpha[t] /= scale[t]
        return alpha, scale

    def _backward(self, log_b, scale):
        T = log_b.shape[0]
        beta = np.zeros((T, self.k))
        beta[-1] = 1.0
        for t in range(T - 2, -1, -1):
            beta[t] = (self.A @ (np.exp(log_b[t + 1]) * beta[t + 1])) / scale[t + 1]
        return beta

    def log_likelihood(self, x):
        _, scale = self._forward(self._log_emission(x))
        return float(np.log(scale).sum())

    # -- one EM step --------------------------------------------------------
    def _em_step(self, x):
        T = len(x)
        log_b = self._log_emission(x)
        alpha, scale = self._forward(log_b)
        beta = self._backward(log_b, scale)
        gamma = alpha * beta
        gamma /= gamma.sum(axis=1, keepdims=True)

        # xi[t, i, j] = P(state t=i, state t+1=j | x)
        xi = np.zeros((T - 1, self.k, self.k))
        for t in range(T - 1):
            m = (
                alpha[t][:, None]
                * self.A
                * (np.exp(log_b[t + 1]) * beta[t + 1])[None, :]
            )
            xi[t] = m / m.sum()

        self.pi = gamma[0]
        self.A = xi.sum(axis=0)
        self.A /= np.maximum(self.A.sum(axis=1, keepdims=True), 1e-12)
        for j in range(self.k):
            w = gamma[:, j]
            self.mu[j] = (w * x).sum() / max(w.sum(), 1e-12)
            self.var[j] = max((w * (x - self.mu[j]) ** 2).sum() / max(w.sum(), 1e-12), 1e-6)
        return float(np.log(scale).sum())

    # -- fitting ------------------------------------------------------------
    def fit(self, x, n_iter=200, tol=1e-6, restarts=5):
        best = None
        for r in range(restarts):
            rng = np.random.default_rng(1000 + r)
            # Init: emission means spread across the data's quantiles.
            qs = np.quantile(x, np.linspace(0.05, 0.95, self.k))
            self.mu = qs + rng.normal(0, 0.01, self.k)
            self.var = np.full(self.k, max(np.var(x), 1e-4))
            # Sticky transitions: staying in a regime is more likely.
            self.A = np.full((self.k, self.k), 0.05)
            np.fill_diagonal(self.A, 0.9)
            self.A /= self.A.sum(axis=1, keepdims=True)
            self.pi = np.full(self.k, 1.0 / self.k)

            prev = -np.inf
            for _ in range(n_iter):
                ll = self._em_step(x)
                if abs(ll - prev) < tol:
                    break
                prev = ll
            ll = self.log_likelihood(x)
            if best is None or ll > best[0]:
                best = (ll, self.pi.copy(), self.A.copy(), self.mu.copy(), self.var.copy())
        ll, self.pi, self.A, self.mu, self.var = best
        # Relabel states by emission mean (ascending = losing first).
        order = np.argsort(self.mu)
        self.pi, self.mu, self.var = self.pi[order], self.mu[order], self.var[order]
        self.A = self.A[np.ix_(order, order)]
        return ll

    # -- Viterbi decoding ---------------------------------------------------
    def viterbi(self, x):
        T = len(x)
        log_b = self._log_emission(x)
        delta = np.full((T, self.k), -np.inf)
        psi = np.zeros((T, self.k), dtype=int)
        delta[0] = np.log(np.maximum(self.pi, 1e-300)) + log_b[0]
        log_A = np.log(np.maximum(self.A, 1e-300))
        for t in range(1, T):
            cand = delta[t - 1][:, None] + log_A
            psi[t] = cand.argmax(axis=0)
            delta[t] = cand.max(axis=0) + log_b[t]
        path = np.zeros(T, dtype=int)
        path[-1] = delta[-1].argmax()
        for t in range(T - 2, -1, -1):
            path[t] = psi[t + 1, path[t + 1]]
        return path


# ---------------------------------------------------------------------------
# Demo data
# ---------------------------------------------------------------------------


def make_demo_csv(path, seed=7):
    """Synthetic 180-day series with known regimes, for trying the script."""
    rng = np.random.default_rng(seed)
    # (days, mean kg/day change)
    regimes = [(50, -0.12), (50, 0.00), (30, 0.09), (50, -0.05)]
    start = datetime(2026, 6, 1, 7, 30)
    weight, rows = 85.0, []
    day = 0
    for n_days, rate in regimes:
        for _ in range(n_days):
            weight += rate + rng.normal(0, 0.15)
            rows.append((start + timedelta(days=day), round(weight, 2)))
            day += 1
    with open(path, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["timestamp", "weight"])
        w.writerows((t.isoformat(), v) for t, v in rows)
    return path


# ---------------------------------------------------------------------------
# Reporting
# ---------------------------------------------------------------------------


def parse_query_date(s):
    """Accept DD-MM-YYYY (as asked) or YYYY-MM-DD; return a date."""
    for fmt in ("%d-%m-%Y", "%Y-%m-%d"):
        try:
            return datetime.strptime(s, fmt).date()
        except ValueError:
            continue
    raise ValueError(f"could not parse date {s!r}: use DD-MM-YYYY")


def state_on_date(obs_times, states, query):
    """Index of the decoded state in force on a date: the state of the
    latest observation on or before that date. Returns (index, measured),
    where measured says whether that date itself had a measurement;
    (None, False) if the date precedes every observation."""
    obs_dates = [t.date() for t in obs_times]
    i = bisect.bisect_right(obs_dates, query) - 1
    if i < 0:
        return None, False
    return i, query in obs_dates


def segments(times, path, labels):
    """Consecutive runs of the same state: (start, end, state, days)."""
    out, start = [], 0
    for i in range(1, len(path) + 1):
        if i == len(path) or path[i] != path[start]:
            out.append((times[start], times[i - 1], labels[path[start]], i - start))
            start = i
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--csv", help="CSV with timestamp,weight columns or timestamp,category,value log rows")
    ap.add_argument("--demo", action="store_true",
                    help="generate sample_weight.csv and fit it")
    ap.add_argument("--states", type=int, default=3, help="hidden states (default 3)")
    ap.add_argument("--date", help="state on this date, DD-MM-YYYY")
    ap.add_argument("--seed", type=int, default=0)
    args = ap.parse_args()

    path = args.csv
    if args.demo or path is None:
        path = make_demo_csv("sample_weight.csv")
        print(f"demo data written to {path}\n")
    times, weights = load_csv(path)
    obs_times, x = daily_changes(times, weights)
    if len(x) < 10:
        sys.exit(f"only {len(x)} usable day-to-day changes in {path}; need more rows")

    hmm = GaussianHMM(args.states, seed=args.seed)
    ll = hmm.fit(x)
    states = hmm.viterbi(x)
    labels = ["losing", "stable", "gaining"] if args.states == 3 else [
        f"state {i}" for i in range(args.states)
    ]
    segs = segments(obs_times, states, labels)

    if args.date:
        query = parse_query_date(args.date)
        i, measured = state_on_date(obs_times, states, query)
        if i is None:
            print(f"{query}: no decoded state yet — "
                  f"first observation is {obs_times[0].date()}\n")
        else:
            seg = next(s for s in segs if s[0] <= obs_times[i] <= s[1])
            note = "measured that day" if measured else (
                "no measurement that day — regime in force from the "
                f"last measurement ({obs_times[i].date()})"
            )
            print(f"{query}: {labels[states[i]]} "
                  f"(segment {seg[0].date()} to {seg[1].date()}, {seg[3]} days; "
                  f"regime mean {hmm.mu[states[i]]:+.4f} kg/day; {note})\n")

    print(f"rows: {len(weights)}  span: {times[0].date()} to {times[-1].date()}  "
          f"weight: {weights[0]:.1f} -> {weights[-1]:.1f} kg")
    print(f"daily changes: n={len(x)}  mean={x.mean():+.4f} kg/day  "
          f"sd={x.std():.4f}  log-likelihood={ll:.1f}\n")

    print("regimes (ordered by mean daily change):")
    for j in range(args.states):
        frac = (states == j).mean() * 100
        print(f"  {labels[j]:>8}: mean {hmm.mu[j]:+.4f} kg/day, "
              f"sd {np.sqrt(hmm.var[j]):.4f}, {frac:.0f}% of days")
    print("\ntransition matrix (rows = from, cols = to):")
    print("          " + "  ".join(f"{l:>8}" for l in labels))
    for j in range(args.states):
        print(f"  {labels[j]:>8} " + "  ".join(f"{hmm.A[j, k]:8.3f}" for k in range(args.states)))
    print(f"\nstarting probabilities: "
          + ", ".join(f"{l} {p:.2f}" for l, p in zip(labels, hmm.pi)))

    print("\ndecoded regimes:")
    for start, end, label, n in segs:
        print(f"  {start.date()} to {end.date()}: {label} ({n} days)")


if __name__ == "__main__":
    main()
