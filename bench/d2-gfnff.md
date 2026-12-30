# D2: GFN-FF topology and hydrogen-bond workspaces

**Accepted for the two registered cold single-point targets.** Both sides
are o-xtb 0.7.11. The reference is the D1 executable from `13295bd` (build
metadata `608957f`). No force-field parameters, cutoffs, OpenMP schedules,
restart policy, convergence conditions or output formats were changed.

## What changed

- The topology distance update keeps Floyd–Warshall pivot order. The matrix
  is symmetric with nonnegative entries. Going via k cannot shorten the pivot
  row or column, so a single scan of column k identifies eligible endpoints
  for both dimensions. Visit those pairs in Fortran column order. This does
  not truncate the matrix or change the topology threshold.
- The old gradient code initialized a logical mask with dimensions
  `N_AB × N_AB × N_H` at each bonded evaluation. It now uses
  `N_AB × bond_hb_nr` and a row-to-slot index. Rows of the same ordered A,H
  atoms share the first slot even across periodic images. An OpenMP atomic
  capture tests and marks the acceptor only once. The slot search can still
  take quadratic time in the number of A,H rows. The change does not imply
  linear memory for the whole program.
- The ordinary bound hydrogen-bond branch gathers the contributions of A,
  B, H and B's neighbors instead of clearing and adding a 3×N buffer for
  every interaction. Repeated atom indices are combined before scaling;
  stress is still accumulated separately for each image. The specialized
  carbonyl, nitro and aromatic branches keep their full scratch buffer.

We did not adopt the alternate repulsion norm or the packed-distance
neighbor-list prototype. The latter alone produced paired reductions of
−1.51% and −3.42%. The table below measures the **combined** retained
changes; it does not establish a separate topology speedup.

## Registered measurements

[Plan](gate-d2.json), Linux GNU Fortran 12 `-O2`, dynamic OpenBLAS, one
OpenMP and BLAS thread on logical CPU 6. Each grid translates the same water
geometry at 4 Å intervals. Run twice in fresh output directories:

```sh
taskset -c 6 python3 bench/tools/decision_gate.py --plan bench/gate-d2.json \
  --baseline OLD --candidate NEW --output NEWDIR
```

Each run used one warmup pair then seven alternating measured pairs per
case. Times are process wall medians in ms. The reported reduction is the
median paired percentage with a bootstrap 95% interval. RSS shows median
`wait4` peaks in KiB and paired median change / change between medians.

| Run | Atoms | Before → after (ms) | Reduction [95%] | RSS before → after | RSS change (%) |
|---|---:|---:|---:|---:|---:|
| 1 | 648 | 246.98 → 213.12 | 13.65% [10.69,15.97] | 191348 → 112756 | −41.07 / −41.07 |
| 2 | 648 | 251.84 → 215.90 | 12.70% [6.23,15.61] | 191348 → 112756 | −41.03 / −41.07 |
| 1 | 1029 | 689.25 → 543.90 | 21.09% [19.28,21.67] | 549368 → 234232 | −57.35 / −57.36 |
| 2 | 1029 | 678.13 → 548.68 | 19.05% [17.89,20.01] | 549372 → 234232 | −57.36 / −57.36 |

All 64 invocations including warmups matched within each target. Both runs
cleared the 10% median goal, positive lower bound and 5% RSS budget. These
water-rich systems are not representative of every GFN-FF workload.

## Attribution and scientific checks

A separate [phase probe](gfn-profile.md) on 1029 atoms measured bonded
work at 97.59 → 7.04 ms and HB/XB at 49.15 → 24.70 ms (medians of three runs after
warmup). Topology generation remained the largest cost. Isolating the pivot
change in nine measured pairs gave only 2.86% and 0.96% median reductions
in the topology section on the two grids, within the noise floor. A single
1536-atom probe pair, outside the gate, matched all energy/gradient values
and used 1405716 → 430752 KiB peak RSS. This is a capacity check, not a
third timing claim.

- The new `gfnff/hb-water-trimer` unit case checks a dense-reference energy,
  gradient norm and selected components. Removing neighbor forces or reversing
  the triple-mask test independently fails the norm check.
- Compared converged JSON excluding provenance and the scientific files for
  the asymmetric trimer (gradient, Hessian, tight optimization), periodic
  trimer, quartz, 33-atom adduct, Taxol and both registered grids. Gradients,
  topology files, charges, Hessian and spectrum matched byte for byte. The
  optimization comparison normalized only the build hash in XYZ comments;
  the baseline exhausted its default budget, so both used `--cycles 2000`
  at unchanged tight tolerance. The 32-case extended CLI comparison matched.
- Single-thread probe energies and gradients matched exactly for Taxol,
  molecular and periodic trimers and both grids. Two- and four-thread checks
  differed from the single-thread reference by at most 1.41e-12 numerically
  (Eh or Eh/bohr); no bitwise cross-thread reproducibility is claimed.
