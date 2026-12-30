# D0: GFN1/2 SCC solve and orbital backtransformation

**Decision: retain the existing solver.** Neither doing all backtransforms
up front nor switching dense drivers justified changing the default. A
smaller change in density construction was also inconclusive. This is a
negative performance result, not a speedup in 0.7.11.

## What work is already avoided?

`scf_module.F90` initializes the overlap solver once per SCF. In `scc_core.f90`
`fact_solve_subspace` reduces the full problem and computes the full spectrum
(tridiagonal reduction and divide-and-conquer). The occupation calculation
uses that spectrum. Only the leading block through the last occupation with
absolute value above 1e-16 is backtransformed for density construction.
The remaining vectors are recovered once on loop exit, not in each cycle.
The density already uses a symmetric rank-k update for the equal-occupation
prefix. Broyden mixes populations and moments, not eigenvectors.

Build `oxtb-gfn-profile` as in [the GFN study](gfn-profile.md), then run in
an empty directory with `XTBPATH` set to the checkout, OMP and BLAS at one:

```sh
"$BUILD/oxtb-gfn-profile" "$XTBPATH/assets/inputs/xyz/taxol.xyz" gfn2 0 on
```

`profile.json` counters, in columns (not times), for these converged probes:

| Method / atoms | AO × iterations | `scc.spectrum_columns` | `scc.occupied_columns` | `scc.final_occupied_columns` | `scc.virtual_columns` |
|---|---:|---:|---:|---:|---:|
| GFN1 / 33 | 108 × 9 | 972 | 459 | 51 | 57 |
| GFN1 / 113 | 350 × 10 | 3500 | 1640 | 164 | 186 |
| GFN2 / 33 | 96 × 11 | 1056 | 561 | 51 | 45 |
| GFN2 / 113 | 299 × 12 | 3588 | 1968 | 164 | 135 |

The final occupied width is **included** in the cumulative occupied count;
only add the virtual count to the latter. For GFN2 Taxol the existing path
therefore transforms 2103 columns rather than 3588. The width can vary with
smearing. The probe counts requested work, not a convergence certificate;
use only successful runs. `test_gfn_profile.py --large` checks column
accounting as well as agreement with the CLI and the uninstrumented probe.

## Cold single-point experiments

Reference: 0.7.10, Linux GNU Fortran 12 `-O2`, dynamic OpenBLAS. Three
throwaway builds replaced just the SCC object, using the same compiler flags
and static project archive. No variant is installed or exposed as an option.

1. **Eager**: call `fact_backtransform` for columns 1 through `ndim` on every
   iteration instead of the occupied range and omit the exit transform.
2. **Full**: once per SCC call also factor a copy of S with `mctc_potrf`;
   copy H into the coefficient buffer and call `solver%fact_solve` with that
   factor each cycle, without either separate backtransform. This includes
   redundant setup and copying, so is not an isolated LAPACK comparison.
3. **Tile**: retain the original solver; after `mctc_syrk` copy the upper
   density triangle to the lower in strips of 32 destination columns.

[Registered plan](gate-d0.json): one warmup pair and nine alternating
measured pairs per target and variant, pinned to logical CPU 6. Reduction
is the median paired wall-time percentage, with 95% bootstrap interval;
negative means slower. No row met the 10% goal with positive lower bound.
The largest of the two median peak-RSS growth measures was 3.85% (budget 5%).

| Target | Eager | Full | Tile |
|---|---:|---:|---:|
| GFN1 adduct | −3.52 [−9.64,−1.42] | +0.94 [−11.53,9.66] | +3.95 [−7.53,9.53] |
| GFN1 Taxol | −4.63 [−13.16,−2.25] | −6.65 [−11.97,−2.62] | +3.48 [−3.55,4.24] |
| GFN2 adduct | −0.88 [−15.38,4.29] | +2.45 [−9.82,5.88] | +2.46 [−1.19,8.35] |
| GFN2 Taxol | −5.37 [−11.66,−0.72] | −4.48 [−11.61,2.10] | +0.93 [−10.59,2.59] |

All three [decision gates](performance-decisions.md) returned `retain`.
Their SP observations are not evidence that a different solver preserves
all gradients, degenerate subspaces or reaction paths. The retained code
adds only optional profile counters, not an alternate scientific path.
To test another build use `taskset -c 6 python3 bench/tools/decision_gate.py
--plan bench/gate-d0.json --baseline OLD --candidate NEW --output NEWDIR`.
