# g-xTB serial phase profile — 0.7.7

This is a hotspot survey, **not** a speedup claim. Build and invocation:
[profiling instructions](README.md#opt-in-g-xtb-phase-profiling). The five
geometries come from `tools/bench_gxtb_hessian.py` (`CASES`). The probe uses
neutral molecules, UHF 2 for O₂ and 0 otherwise, 0 K, accuracy 1e-7 and
0.005 bohr for numerical/response. Release, gfortran -O2, Linux/WSL,
Core Ultra 7 155H, CPU 6, OMP and OpenBLAS one thread. Results describe the
working build during integration. The machine was shared for the survey.

## Where analytic time went

One retained profile per molecule after warmup. Shares in percent of the
profile root; first four columns are **exclusive**, CPKS is **inclusive**
(including transforms and kernel). The five columns are disjoint, not exhaustive.

| Molecule | H0 + ACP | Mixed moments | First moments | Nuclear tangent | CPKS | Columns / pairs |
|---|---:|---:|---:|---:|---:|---:|
| O₂ | 31.3 | 33.4 | 17.2 | 8.8 | 0.58 | 6 / 36 |
| H₂O | 40.5 | 29.6 | 15.1 | 7.5 | 0.30 | 9 / 81 |
| bent HCN | 35.8 | 32.4 | 15.9 | 8.5 | 0.82 | 9 / 81 |
| NH₃ | 42.4 | 29.2 | 14.3 | 7.6 | 0.32 | 12 / 144 |
| CH₃OH | 43.1 | 29.8 | 14.3 | 7.6 | 0.26 | 18 / 324 |

The first three columns together account for roughly 82–87% here. Test reuse
of one-direction moments and shared work inside `explicit_mixed` before
optimizing the response solver. Do not extrapolate these shares to larger
systems or change screening, stencils, SCF accuracy or state selection to
improve them. An additional capacity check on an approximate staggered ethane
(8 atoms) completed in 11.6 s of root time, 24 columns and 576 pairs. That is
one observation, not a scaling fit.

## Instrumentation cost and checks

100,000 empty start/stop pairs took 1.01 ms disabled and 5.39 ms enabled in
one Release run. End-to-end overhead includes JSON output and process noise.
After the test matrix finished, `--quick --repeat-overhead 15` (one discarded
warmup pair, alternating order, median off/on in ms) gave water gradient
6.97/7.18, numerical 23.40/25.37, response 23.72/23.34 and analytic
250.26/260.17. A seven-pair run overlapping other work gave response +21.8%
instead of −1.6%. Do not subtract a fixed correction; measure speed with the
profiler **off**, using the [A/B driver](README.md).

Across Release, checked Debug and static Linux the on/off result streams agreed
for all five molecules and all four sources. The tests check root accounting,
SCF histories, work counts and failed jobs. These comparisons test instrumentation
invariance, not the underlying physical accuracy; see the separate
[Hessian acceptance report](gxtb-hessian-0.7.6.md).
