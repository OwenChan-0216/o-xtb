# D1: GFN0 PEEQ overlap and H0 gradient

**Accepted for GFN0.** The baseline is the 0.7.11 tree at `608957f` (the
frozen executable was built at the version bump, with `8c51bc0` in its
build metadata). Neither the product version nor the Hamiltonian changed.

## What changed

PEEQ needs overlap, not the other nine multipole components. For a primitive
pair of s/p shells, `src/intgrad.f90` now builds four one-dimensional factors
per axis once, then indexes them for all Cartesian pairs. With shifts a and b
from the two centers to the product center and second moment t, these are
1, a, b and ab+t. For the bra derivative the corresponding shifted polynomials
are `2 ai (x+a)` and `2 ai (x+a)^2 - 1`; odd Gaussian moments vanish.
Higher angular momenta use the general overlap and overlap-gradient routines.
No primitive screening, coefficient order, PBC images, EEQ charge solve,
D4, orthogonalization or diagonalization setting changed. No cache survives a
primitive pair. A separate H0 contraction rearrangement was not adopted.

## Cold native single points

Linux, GNU Fortran 12 `-O2`, dynamic OpenBLAS, OMP and BLAS one thread,
CPU 6. Two runs of the same [registered plan](gate-d1.json), each with one
warmup and 11 measured AB/BA pairs per target. To repeat in a fresh directory:

```sh
taskset -c 6 python3 bench/tools/decision_gate.py --plan bench/gate-d1.json \
  --baseline OLD --candidate NEW --output NEWDIR
```

Times are median process wall ms. Reduction is the median of paired
percentages with its bootstrap 95% interval, not the ratio of the medians.
RSS changes are the paired median and the shift between median `wait4` peaks.

| Run | System | Before → after (ms) | Reduction [95%] | RSS change (%) |
|---|---|---:|---:|---:|
| 1 | 33-atom adduct | 19.74 → 14.83 | 24.70% [20.61,30.99] | +0.67 / 0.00 |
| 2 | 33-atom adduct | 19.31 → 14.37 | 25.89% [24.80,29.46] | −0.36 / −0.36 |
| 1 | Taxol (113 atoms) | 94.43 → 63.40 | 32.30% [30.41,34.06] | +0.17 / +0.07 |
| 2 | Taxol (113 atoms) | 92.69 → 63.96 | 30.88% [30.50,34.67] | 0.00 / 0.00 |

Both targets passed the 10% time and 5% RSS criteria twice. All 96 samples
including warmups had matching observations within each case. These are not
estimates for other BLAS implementations, machines or methods.

## Where the time went

Separate [GFN probe](gfn-profile.md) runs, seven paired observations after
warmup, median internal ms. The two component columns are inside singlepoint.

| System | Integral build | H0 gradient | Singlepoint |
|---|---:|---:|---:|
| Water | 0.031 → 0.017 | 0.030 → 0.011 | 0.253 → 0.199 |
| Adduct | 2.426 → 0.517 | 4.079 → 0.904 | 8.416 → 3.405 |
| Taxol | 15.486 → 4.313 | 27.934 → 8.464 | 67.252 → 37.656 |
| Quartz (periodic) | 0.811 → 0.501 | 1.316 → 0.941 | 7.309 → 6.375 |

Water initialization alone took 4.59 → 4.68 ms; do not extrapolate a large
cold-start improvement to tiny jobs. A supplemental 33-atom `--gfn 0 --opt
tight --norestart --ljson` comparison took 407.34 → 147.54 ms (seven paired
runs after warmup). All 43 trajectory frames matched after normalizing only
the embedded build commit. This was not a registered performance target.

## Correctness controls

- `o-xtb/peeq` includes `overlap-factors`, checking all s/p/d Cartesian pairs
  at unequal exponents and nonuniform signed coefficients against the general
  polynomials. Reversing either the pp second moment or a derivative term in
  disposable builds independently failed this test.
- An offline primitive-contraction comparison swept 96 geometries and all 16
  ordered s/p/d/f combinations with three primitives per component, including
  zero separation and screened pairs. All 192,000 printed values (overlap,
  gradient-path overlap and three derivatives, 17 decimal places) matched.
- Compared converged JSON excluding provenance, gradients including quartz,
  charged water and triplet oxygen, adduct Molden and WBO, water Hessian and
  frequencies, and both water and adduct tight optimization trajectories.
  Selected scientific files matched byte for byte apart from the build hash.
  The 31-case extended CLI comparison also matched, including both expected
  refusals. Retain the general formulas as the reference for future changes.
