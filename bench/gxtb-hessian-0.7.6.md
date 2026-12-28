# g-xTB 2.0.1 Hessian acceptance and timings (0.7.6)

**Keep numerical as the default.** The analytic path was more accurate against
extrapolated cold gradients on these fixtures, not faster. The implementation
solves electronic response once per Cartesian coordinate but rebuilds explicit
intermediates for each ordered pair of coordinates, including four local
four-point stencils. It is not a fully closed-form or large-system speed claim.

## What was measured

Static Linux x86-64 binaries, Intel Core Ultra 7 155H, one pinned logical CPU,
OpenMP and BLAS limited to one thread, 0 K, no restart. The archived 0.7.4
binary (SHA256 `f8a6aaf27b252d9602db7ddb2f18d6d6679b57b34d92fb69e677635dda9facf1`)
provides the original cold-gradient numerical baseline. This is **not** a
timing of the official g-xtb executable; a separate comparison follows below.
The current numerical path produced
identical printed matrices and frequencies to the baseline for each route.
Each cell is the median wall time in ms of seven interleaved CLI processes
after one warm-up per configuration, including startup and output. Timings
are machine-specific, not CI assertions. The [script](tools/bench_gxtb_hessian.py)
contains the exact geometries and prints the individual samples as JSON lines.

```sh
taskset -c 6 python3 bench/tools/bench_gxtb_hessian.py "$NEW" --baseline "$OLD" --runs 7 --native
taskset -c 6 python3 bench/tools/bench_gxtb_hessian.py "$NEW" --baseline "$OLD" --runs 7 --sweep
```

Use an available CPU on the local host. Without `--baseline`, the same
binary's numerical source is used. Ratio below is **analytic / old time**:
larger means slower. Do not compare costs across Hamiltonians. On water,
`--gfn ff`, `0`, `1` and `2` all accepted numerical and rejected both new
sources, as required. Optimization levels are not Hessian accuracy levels.

## Native `--hess`: cost and difference from original output

| Molecule | Old | Numerical | Response | Analytic | Ratio | max abs Δν (analytic vs old), cm⁻¹ |
|---|---:|---:|---:|---:|---:|---:|
| triplet O₂ | 14.63 | 14.05 | 15.11 | 98.94 | 6.76 | 0.03 |
| H₂O | 17.90 | 18.44 | 20.30 | 217.33 | 12.14 | 0.07 |
| bent HCN | 27.28 | 26.60 | 29.71 | 340.69 | 12.49 | 0.07 |
| NH₃ | 33.83 | 33.99 | 38.54 | 593.92 | 17.56 | 0.05 |
| CH₃OH | 114.60 | 114.12 | 129.82 | 3265.71 | 28.50 | 0.09 |

The old native spectrum is a compatibility comparison, not ground truth.
Only the new native sources provide g-xTB IR intensities. Suite intensity
columns are placeholders. No Raman support is implied.

## Separate comparison to the official g-xtb 2.0.1 program

Run the native benchmark again with `--official /path/to/g-xtb/bin/xtb`
(SHA256 `1b4e30b68ed4e88b4075f60d97f4756ee440fe92d3294cc20826d53f8121cd26`).
The timings below use the same **input** coordinates as above. The ratio is
analytic / official wall time in this second run. The final column is a
separate, untimed near-stationary check: generate `xtbopt.xyz` once with
0.7.6 `--gxtb --opt vtight --norestart --uhf N`, then give that file to both
programs with `--gxtb --hess --norestart --uhf N`, adding `--hess-source
analytic` only to oxtb. N is 2 for O₂ and 0 otherwise. Compare sorted
frequencies in `vibspectrum` in cm⁻¹.

| Molecule | Official ms | Analytic ms | Response ms | Ratio | max abs Δν input | max abs Δν optimized |
|---|---:|---:|---:|---:|---:|---:|
| triplet O₂ | 21.11 | 100.67 | 15.31 | 4.77 | 0.02 | 0.03 |
| H₂O | 25.34 | 217.81 | 20.52 | 8.59 | 4.33 | 0.25 |
| bent HCN | 33.50 | 333.19 | 30.39 | 9.95 | 60.45 | 0.40 |
| NH₃ | 38.82 | 585.15 | 38.31 | 15.07 | 2.48 | 0.38 |
| CH₃OH | 106.21 | 3259.26 | 130.74 | 30.69 | 30.00 | 0.95 |

The input discrepancies are real: even the current **numerical** route differs
from official by 60.44 cm⁻¹ on bent HCN and 29.91 cm⁻¹ on methanol. These are
cross-program output differences, not isolated derivative errors. Do not infer
agreement on arbitrary nonstationary inputs, or attribute the full gap to
projection alone. The two programs also have different builds and host drivers.

## Suite `--lvib`: independent numerical reference

Same-geometry, same-route on-disk matrices in Eh/bohr², after normal Suite
processing (linear O₂ does not use the nonlinear projection). The reference
is `(4 H(0.001) − H(0.002))/3`, independently reconverged numerical gradients
at SCC accuracy `1e-7`, steps in bohr. Δν uses the 0.001-bohr spectrum, not
extrapolated rounded frequencies. The print resolutions are 1e-10 Eh/bohr²
and 0.01 cm⁻¹. Differences near those resolutions are not absolute accuracy
claims. This checks differentiation of the model, not error vs experiment.

| Molecule | Old | Numerical | Response | Analytic | Ratio | max abs analytic ΔH | max abs analytic Δν (cm⁻¹) |
|---|---:|---:|---:|---:|---:|---:|---:|
| triplet O₂ | 14.06 | 13.99 | 14.90 | 100.08 | 7.12 | 3.33e-11 | 0.00 |
| H₂O | 18.55 | 18.71 | 20.72 | 220.97 | 11.91 | 3.33e-11 | 0.01 |
| bent HCN | 27.36 | 28.92 | 31.39 | 345.24 | 12.62 | 1.00e-10 | 0.00 |
| NH₃ | 35.05 | 35.27 | 39.85 | 608.69 | 17.36 | 4.67e-10 | 0.00 |
| CH₃OH | 112.89 | 116.26 | 134.29 | 3284.80 | 29.10 | 2.97e-9 | 0.01 |

| Source / step (bohr) | SCC accuracy | Accepted | max abs ΔH | max abs Δν (cm⁻¹) | Time / old |
|---|---:|---:|---:|---:|---:|
| Original numerical / .005 | .3 | 5/5 | 5.15e-5 | .08 | 1 |
| Numerical / .005 | .01 | 5/5 | 4.98e-5 | .08 | .99–1.04 |
| Numerical / .005 | .0001 | 5/5 | 4.99e-5 | .08 | 1.02–1.10 |
| Numerical / .005 | 1e-7 | 5/5 | 4.99e-5 | .08 | 1.04–1.13 |
| Numerical / .001 | 1e-7 | 5/5 | 1.99e-6 | 0 (reference spectrum) | 1.06–1.13 |
| Response / .005 | 1e-7 | 5/5 | 4.71e-5 | .07 | 1.06–1.19 |
| Response / .001 | 1e-7 | 5/5 | 1.88e-6 | .00 | 1.09–1.20 |
| Analytic | .3 | 0/5 | — | — | — |
| Analytic | .01 | 1/5 (NH₃) | 9e-10 | .01 | 17.36 |
| Analytic | .0001 | 5/5 | 2.97e-9 | .01 | 7.12–29.06 |
| Analytic (default reference accuracy) | 1e-7 | 5/5 | 2.97e-9 | .01 | 7.12–29.10 |

The sweep varies `--lvib-sccacc`, not the optimizer convergence level. Loose
SCFs that fail stationarity are refused, not counted as speedups. Tightening
SCC alone did not eliminate the .005-bohr truncation error. Response with
a smaller step is a useful cross-check, not a demonstrated speedup.

## Acceptance and limits

- `o-xtb/gxtb-analytic_hessian` checks full **unsymmetrized** matrices,
  translational invariance, dipole derivatives and independent cold gradients.
  On methanol, a stencil crossing the primitive cutoff gave raw asymmetry
  6.41e-9 and error 1.22e-8 Eh/bohr². Holding the reference screening branch
  reduced these to 2.77e-12 and 3.02e-9. This does not make cutoff crossings
  or electronic state changes differentiable.
- `o-xtb/gxtb-hessian-acceptance` checks water at 0 and 15000 K, triplet
  oxygen, bent HCN and ammonium, using different geometries from the timing
  set for O₂ and HCN. Maximum matrix error 9.33e-9 Eh/bohr², stable frequency
  difference .01 cm⁻¹, minimum absolute mode overlap >.9999999. Use the
  Fortran probe for raw nonlinear matrices: `--lvib-no-project` can fail
  rigid-mode classification on nonlinear nonstationary geometries.
- On the same NH₃ PRFO saddle, the Suite imaginary frequencies were −998.40,
  −998.75 and −998.73 cm⁻¹ for numerical, analytic and response respectively.
  The imaginary directions agreed up to sign (absolute overlap >.99999).
  All three GS paths ended in opposite wells (signed N height relative to
  the H plane about ±.366 Å), endpoint energies within 3e-9 Eh of numerical.
- Cold-SCF dipole derivatives remain the independent oracle. The observed
  discrepancy with axtb's analytic dipole derivatives has not been resolved;
  do not claim bitwise parity or validated experimental intensities.

Retain the numerical option for fallback **by explicit user choice**. Do not
promote analytic to default without larger-system profiling, response stability
checks and new evidence of a time advantage at matched error.
