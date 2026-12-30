# Native GFN phase survey

Use the [standalone GFN probe](README.md#opt-in-native-gfn-phase-profiling).
This is a breakdown of one cold energy-and-gradient calculation, **not** a
comparison of accuracy or a claim of speedup. GFN0/1/2 use the calculator's
parameter, basis and wavefunction constructors, then the same unsolvated
`peeq` or `scf` entry as native xTB. GFN-FF uses its normal constructor and
single point. There is no cached topology or wavefunction. Use the CLI A/B
driver instead for end-to-end comparisons.

## Measurement

Linux/WSL, Intel Core Ultra 7 155H, CPU 6, gfortran Release -O2, OpenBLAS,
OMP and BLAS one thread. On the 0.7.7 development tree, each case used one
warmup pair, then five alternating on/off pairs in fresh directories with
`XTBPATH` set to the checkout. Values below are medians over the five **on**
runs. For each share, divide the section seconds by `total.inclusive_s` in
that run **before** taking the median. Root time includes reading geometry,
method initialization, the calculation and writing `result.dat`, but excludes
process startup, MCTC bootstrap, JSON serialization and shutdown. Do not add
an inclusive parent to its children. Unclassified work remains in its parent's
exclusive time.

Fixtures: `bench/inputs/water.xyz`, the 33-atom adduct
`examples/structures/anthracene_maleic_anhydride/product.xyz`,
`assets/inputs/xyz/taxol.xyz` (113 atoms), and `assets/inputs/coord/quartz.3d.coord`
(9 atoms, periodic). All have UHF 0. The acceptance suite additionally checks
triplet O₂ for GFN1/2. Small cases are particularly sensitive to startup and
parameter lookup. Re-measure on your own hardware before choosing an algorithm.

## GFN1 and GFN2

| Method / fixture | Root ms | Iterations | SCC loop | Solve | Occupied backtransform | Gradient |
|---|---:|---:|---:|---:|---:|---:|
| GFN1 water | 2.81 | 5 | 10.3% | 1.7% | 0.4% | 1.9% |
| GFN1 adduct | 20.42 | 9 | 35.1% | 26.0% | 4.1% | 31.1% |
| GFN1 Taxol | 187.99 | 10 | 54.6% | 38.6% | 9.0% | 23.6% |
| GFN2 water | 5.53 | 8 | 7.5% | 0.9% | 0.2% | 0.9% |
| GFN2 adduct | 21.68 | 11 | 49.2% | 26.0% | 4.2% | 13.2% |
| GFN2 Taxol | 165.19 | 12 | 71.6% | 36.8% | 8.8% | 12.2% |

`Solve` and `Occupied backtransform` are **inside** `scc.loop`. The former
is `fact_solve_subspace`, including the reduction to standard form; it is not
just the LAPACK eigenvalue kernel. The final virtual backtransform is separate.
`scc.solver_initialization` includes workspace preparation and overlap
factorization before the loop. The gradient column is `scc.gradient` after
the loop, not the cost of a separate gradient job. Multipoles are only timed
when present. The final converged iteration skips mixing. On Taxol the
solve is a substantial candidate, but optimizing it alone would not address
most of the total cost. GFN1 also warrants integral and gradient work.

## GFN0 and GFN-FF

- GFN0 Taxol (80.14 ms): H0 gradient 36.0%, integral build 21.3%,
  diagonalization group 16.9%. The last includes thermal occupations, density
  and shell populations, **not** the separately timed orthogonalization.
  Quartz (12.56 ms) instead spent 35.4% in method initialization and 17.5%
  in D4 energy/gradient. PBC labels indicate work on a periodic input, not
  the incremental overhead of periodicity. Gas and periodic cases are not
  subtracted from one another.
- GFN-FF Taxol (12.51 ms): topology generation including neighbors 57.9%,
  HB/XB evaluation 10.6%, HB neighbor setup 7.4%. Quartz (126.16 ms):
  topology generation including neighbors 84.0%. These are cold-start shares;
  they do not describe repeated evaluations with an existing topology.
  Bonding, dispersion and repulsion regions include their fused force work.

**Acceptance.** `test_gfn_profile.py --large` checks 16 successful cases,
invalid spin for all methods and two unsupported periodic paths. It requires
identical on/off numeric streams and agreement with native CLI energy and
all gradient components to 1e-10 in atomic units. The profile is serial;
no threaded attribution, memory scaling, warm starts, solvent or solver
changes are part of this measurement.
