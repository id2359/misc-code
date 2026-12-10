#!/usr/bin/env python3
"""
The Taung teeth test, rebuilt: Bronowski & Long (Nature, 1951) as a runnable demo.

Bronowski's point was methodological. Zuckerman had compared fossil teeth to ape
teeth one measurement at a time and found every dimension could be matched in some
ape. Bronowski and Long argued that a tooth is a unit: its measurements are
correlated, so the right test treats the set of measurements as one multivariate
profile and asks Fisher's discriminant function to separate the known groups.

This script recreates that structure with synthetic data:

  * two reference groups of lower milk canines -- 40 human, 44 chimpanzee
    (the sample sizes Bronowski and Long actually used);
  * four measurements per tooth, strongly correlated through a shared "overall
    size" factor, with the groups differing mainly in *shape* (the pattern of
    proportions), not in any single dimension;
  * one "fossil" specimen drawn from neither group -- intermediate in shape and
    offset in a direction the discriminant cannot see -- to reproduce the
    Yates & Healy (1951) caveat: a discriminant will still force a verdict on a
    specimen that belongs to neither group, and only a typicality check
    (Mahalanobis distance to each group) reveals the problem.

Everything is synthetic. The real 1951 measurements are not reproduced; the demo
shows the statistical mechanism, not the historical data.

Run:  python3 taung_teeth_demo.py
Outputs a printed report and taung_teeth.png beside the script.
"""

import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from scipy import stats

SEED = 1951
rng = np.random.default_rng(SEED)

# ---------------------------------------------------------------------------
# 1. Synthetic teeth.
#
# Four measurements (mm) of a lower milk canine:
#   L  = mesiodistal length      B  = buccolingual breadth
#   H  = crown height            A  = basal area proxy (L x B, scaled)
#
# Each tooth has a latent overall-size factor s ~ N(0, 1) that pushes all four
# measurements up and down together -- this is the correlation Zuckerman's
# one-at-a-time tests ignored. The groups differ in shape: chimp canines are
# relatively taller and narrower (a fighting tooth), human canines relatively
# shorter and broader. No single measurement separates them cleanly, because
# the size factor smears every dimension across both groups.
# ---------------------------------------------------------------------------

MEAS = ["L (length)", "B (breadth)", "H (height)", "A (area)"]

# group mean shapes (mm) and per-measurement loadings on the size factor
HUMAN_MEAN = np.array([5.9, 5.6, 5.2, 6.1])
CHIMP_MEAN = np.array([6.1, 5.3, 5.9, 6.0])
SIZE_LOADING = np.array([0.55, 0.50, 0.45, 0.60])   # shared size factor
NOISE_SD = np.array([0.22, 0.20, 0.24, 0.26])       # independent noise


def make_teeth(n, mean):
    s = rng.standard_normal((n, 1))
    noise = rng.standard_normal((n, 4)) * NOISE_SD
    return mean + s * SIZE_LOADING + noise


human = make_teeth(40, HUMAN_MEAN)
chimp = make_teeth(44, CHIMP_MEAN)

# The "fossil": shape intermediate between the groups (closer to human), but
# shifted along a direction orthogonal to the human-chimp axis -- e.g. an
# unusually large basal area for its length and breadth. It belongs to neither
# reference group, as an australopithecine would.
FOSSIL = np.array([6.0, 5.55, 5.35, 7.3])

# ---------------------------------------------------------------------------
# 2. Zuckerman's approach: one measurement at a time.
# ---------------------------------------------------------------------------

print("=" * 72)
print("STEP 1 -- Zuckerman's approach: compare each measurement separately")
print("=" * 72)
for j, name in enumerate(MEAS):
    h, c = human[:, j], chimp[:, j]
    t, p = stats.ttest_ind(h, c)
    overlap = (min(h.max(), c.max()) - max(h.min(), c.min()))
    span = max(h.max(), c.max()) - min(h.min(), c.min())
    print(f"{name:14s} human {h.mean():5.2f}  chimp {c.mean():5.2f}  "
          f"t = {t:+5.2f}  p = {p:.3f}  range overlap {100*overlap/span:4.0f}%")
print("\nThe ranges overlap on every dimension. Judged one at a time, almost any")
print("fossil value can be 'matched' in one group or the other -- Zuckerman's")
print("conclusion. The measurements are correlated, so these tests are not")
print("independent pieces of evidence; they mostly re-measure overall size.")

# ---------------------------------------------------------------------------
# 3. Bronowski & Long's approach: Fisher's discriminant function.
#
# Find the linear combination w.x that maximises between-group separation
# relative to within-group scatter:  w = S_w^{-1} (mu_h - mu_c).
# Because S_w contains the size correlation, w automatically cancels the size
# factor and keeps the shape contrast.
# ---------------------------------------------------------------------------

mu_h, mu_c = human.mean(axis=0), chimp.mean(axis=0)
Sw = (np.cov(human.T) * (len(human) - 1) + np.cov(chimp.T) * (len(chimp) - 1)) \
    / (len(human) + len(chimp) - 2)
w = np.linalg.solve(Sw, mu_h - mu_c)
w = w / np.linalg.norm(w)

score_h = human @ w
score_c = chimp @ w
score_f = FOSSIL @ w
threshold = 0.5 * (score_h.mean() + score_c.mean())

print("\n" + "=" * 72)
print("STEP 2 -- Bronowski & Long: the discriminant function")
print("=" * 72)
print("Discriminant weights (unit norm):")
for name, wi in zip(MEAS, w):
    print(f"  {name:14s} {wi:+.3f}")
print("Note the pattern: breadth positive, height negative, and the size-like")
print("measurements nearly cancel -- the function is a *shape* contrast.")

# leave-one-out cross-validation of the discriminant
def loo_accuracy(Xh, Xc):
    correct = total = 0
    for X, is_human in ((Xh, True), (Xc, False)):
        for i in range(len(X)):
            train_h = np.delete(Xh, i, axis=0) if is_human else Xh
            train_c = Xc if is_human else np.delete(Xc, i, axis=0)
            m1, m2 = train_h.mean(axis=0), train_c.mean(axis=0)
            S = (np.cov(train_h.T) * (len(train_h) - 1)
                 + np.cov(train_c.T) * (len(train_c) - 1)) \
                / (len(train_h) + len(train_c) - 2)
            wi = np.linalg.solve(S, m1 - m2)
            thr = 0.5 * (m1 @ wi + m2 @ wi)
            pred_human = X[i] @ wi > thr
            correct += (pred_human == is_human)
            total += 1
    return correct / total

acc = loo_accuracy(human, chimp)
print(f"\nLeave-one-out classification accuracy: {100*acc:.1f}% "
      f"({len(human)+len(chimp)} teeth)")
print(f"Human scores:  mean {score_h.mean():+.2f}, range "
      f"[{score_h.min():+.2f}, {score_h.max():+.2f}]")
print(f"Chimp scores:  mean {score_c.mean():+.2f}, range "
      f"[{score_c.min():+.2f}, {score_c.max():+.2f}]")
verdict = "human" if score_f > threshold else "chimpanzee"
print(f"\nFossil discriminant score: {score_f:+.2f}  ->  classified as {verdict}.")
print("On Bronowski & Long's test, the fossil is not a chimpanzee tooth and")
print("falls on the human side -- their 1951 conclusion for Taung and Kromdraai.")

# ---------------------------------------------------------------------------
# 4. Yates & Healy's caveat: typicality.
#
# A discriminant must assign every specimen to one of its two groups. The
# honest extra question is whether the specimen is typical of either group:
# Mahalanobis distance to each centroid, converted to a chi-square tail
# probability on 4 degrees of freedom.
# ---------------------------------------------------------------------------

print("\n" + "=" * 72)
print("STEP 3 -- Yates & Healy's caveat: is the fossil typical of either group?")
print("=" * 72)
Sw_inv = np.linalg.inv(Sw)
for label, mu in (("human", mu_h), ("chimpanzee", mu_c)):
    d = FOSSIL - mu
    d2 = float(d @ Sw_inv @ d)
    p = 1 - stats.chi2.cdf(d2, df=4)
    print(f"Mahalanobis D^2 to {label:11s} centroid: {d2:6.2f}   "
          f"typicality p = {p:.4f}")

# typicality of the reference teeth themselves, for calibration
def typicality_p(X, mu):
    d = X - mu
    d2 = np.einsum("ij,jk,ik->i", d, Sw_inv, d)
    return 1 - stats.chi2.cdf(d2, df=4)

print(f"\nFor comparison, the least typical genuine human tooth has "
      f"p = {typicality_p(human, mu_h).min():.3f},")
print(f"and the least typical genuine chimpanzee tooth p = "
      f"{typicality_p(chimp, mu_c).min():.3f}.")
print("\nThe fossil is atypical of BOTH groups. The discriminant's verdict")
print("'human' really means 'closer to human than to chimpanzee along the")
print("shape axis' -- it cannot say 'neither'. That is Yates & Healy's point,")
print("and it is exactly what an australopithecine should look like: on the")
print("human side of the shape divide, but not a member of either modern group.")

# ---------------------------------------------------------------------------
# 5. Plot: (a) two raw measurements overlap; (b) discriminant scores separate.
# ---------------------------------------------------------------------------

fig, axes = plt.subplots(1, 2, figsize=(11, 4.6))

ax = axes[0]
ax.scatter(chimp[:, 1], chimp[:, 2], s=28, alpha=0.75, label="chimpanzee (n=44)")
ax.scatter(human[:, 1], human[:, 2], s=28, alpha=0.75, label="human (n=40)")
ax.scatter([FOSSIL[1]], [FOSSIL[2]], s=160, marker="*", color="crimson",
           edgecolor="k", zorder=5, label="fossil")
ax.set_xlabel("B -- breadth (mm)")
ax.set_ylabel("H -- crown height (mm)")
ax.set_title("Two raw measurements:\nthe groups overlap")
ax.legend(fontsize=8)

ax = axes[1]
bins = np.linspace(min(score_c.min(), score_h.min()) - 0.3,
                   max(score_c.max(), score_h.max()) + 0.3, 22)
ax.hist(score_c, bins=bins, alpha=0.7, label="chimpanzee")
ax.hist(score_h, bins=bins, alpha=0.7, label="human")
ax.axvline(threshold, color="k", ls="--", lw=1, label="decision threshold")
ax.axvline(score_f, color="crimson", lw=2, label="fossil")
ax.set_xlabel("discriminant score  w . x")
ax.set_ylabel("teeth")
ax.set_title("Discriminant scores:\nthe groups separate")
ax.legend(fontsize=8)

fig.tight_layout()
fig.savefig("taung_teeth.png", dpi=150)
print("\nPlot written to taung_teeth.png")
