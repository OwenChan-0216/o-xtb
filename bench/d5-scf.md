# D5: g-xTB SCF solver and mixer experiments

**Retain SYGV and Fock DIIS.** No candidate passed both the electronic-state
checks and the two-size performance gate. The patches in `d5-variants/` are
isolated experiments against `ac05470`, not runtime options. The installed
calculator, its restart policy and its convergence criteria are unchanged.

## What was measured

On Linux x86-64 (Core Ultra 7 155H, CPU 6, gfortran 12.2 `-O2`, OpenBLAS,
one OMP and BLAS thread), the cold gradient profile at SCF accuracy 1e-7
showed the following **inclusive** times in one diagnostic run. They are not
paired speed estimates. The first column counts atoms, AOs and iterations.

| molecule | total ms | eigensolve ms | mixing ms |
|---|---:|---:|---:|
| adduct 33 / 96 / 22 | 140.27 | 24.53 | 3.05 |
| Taxol 113 / 299 / 23 | 1913.25 | 485.83 | 43.77 |

The eigenproblem accounted for about 17% and 25% respectively. Moving from
SYGV to a single overlap factorization, SYGST reduction, SYEVD and triangular
back-transform cut the measured Taxol eigensolve to 150.50 ms. That does not
translate directly into full-task gains, particularly at the default accuracy
where both molecules take nine SCF steps.

For mixer diagnostics we dumped the residual Gram matrix just before each
`diis_weights` call in a separate build. Across both accuracies, the largest
2-norm condition numbers were 6.19e8 / 1.51e8 (adduct / Taxol), but only
3.20e4 / 1.68e4 after scaling entries by `sqrt(Gii Gjj)`. Neither large raw
values nor zero solver fallbacks alone justify dropping older residuals.

## Electronic-state screen

Each variant ran water, triplet O2, water at 15000 K, NH4+, 12- and 24-atom
water clusters, adduct and Taxol, each at accuracy 1 and 1e-7. These were
cold gradients, not energy-only SCFs. All 128 evaluations including the
reference converged without fallback. Compare each setting separately.
The maximum absolute component errors below are relative to SYGV/DIIS.

| variant | energy (Eh) | gradient (Eh/bohr) | occupations | AO density per spin | rejected / 16 |
|---|---:|---:|---:|---:|---:|
| `workspace`: retain SYGV work vector for one SCF | 0 | 0 | 0 | 0 | 0 |
| `chol`: Cholesky once, SYGST, SYEV, TRSM | 0 | 0 | 0 | 0 | 0 |
| `sygvd`: generalized divide and conquer | 4.55e-13 | 3.38e-12 | 8.88e-16 | 1.21e-11 | 0 |
| `chol_evd`: as `chol` with SYEVD | 4.55e-13 | 3.38e-12 | 8.88e-16 | 1.21e-11 | 0 |
| `history`: cap DIIS at four | 3.40e-8 | 1.80e-5 | 3.16e-9 | 1.33e-4 | 8 |
| `damping`: initial linear mixing 0.1 instead of 0.2 | 1.00e-7 | 2.71e-5 | 1.37e-10 | 1.78e-4 | 6 |
| `broyden`: modified Broyden | 6.03e-8 | 5.58e-5 | 1.73e-10 | 2.37e-4 | 8 |

Limits: 1e-8 Eh and 1e-7 each for gradient, occupations and density. We
also check `max|FC − SCε|` (Eh) for the actual mixed Fock and `max|CᵀSC − I|`
against 1e-10; observed maxima were below 4e-15 and 1.2e-14 respectively.
Density comparison avoids arbitrary orbital signs and rotations among equally
occupied states. It is a conservative root screen, not a proof of uniqueness.

All mixer rejections occurred at accuracy 1. The tight runs cannot substitute
for those failures. A different stopping point is not itself proof of a
root switch. With seven normalized differences, unit weights, α=0.2 and
regularizer ω₀=0.01, Broyden also needed 33/35 tight steps versus 22/23 for
DIIS. None of the mixers qualified for speed ranking.

## End-to-end decision

`gate-d5.json` requires at least 10% median time reduction on **each** target,
positive bootstrap lower bounds and at most 5% RSS growth. Cold default CLI
`--gxtb --grad`, one warmup and seven AB/BA pairs per input and trial.
Values are paired median reductions with 95% bootstrap intervals, in percent.
The two divide-and-conquer variants were repeated in reverse variant order.

| variant / trial | adduct | Taxol |
|---|---:|---:|
| workspace | +0.16 [−3.82, 1.27] | −0.91 [−2.59, 0.52] |
| chol | +1.68 [−2.77, 4.00] | +0.60 [−1.60, 1.97] |
| sygvd 1 | −0.33 [−0.99, 3.00] | +9.63 [9.11, 11.98] |
| sygvd 2 | +2.07 [−1.51, 5.43] | +9.19 [7.99, 12.39] |
| chol_evd 1 | +6.13 [−3.29, 9.72] | +10.24 [5.86, 10.62] |
| chol_evd 2 | +4.98 [1.78, 11.65] | +13.66 [6.13, 14.22] |

All 192 timed and warmup processes passed the CLI science checks. Worst RSS
increase was 1.22% across the two memory statistics. All six verdicts were
`retain`. A size-specific crossover would need additional independent sizes,
BLAS implementations and stable roots; we did not infer one from Taxol.

## Reproduce

Use two clean trees of this revision and identical release flags. In the
candidate tree apply exactly one patch before building, for example
`git apply bench/d5-variants/chol_evd.patch`. These patches intentionally
include rejected changes; never stack them or use them in a release build.
Build `oxtb`, `oxtb-profile` and `oxtb-scf-probe` in each tree. The probes
are excluded from normal builds and are not installed.

```sh
python3 bench/tools/test_scf_probe.py "$BASE/oxtb-scf-probe"
python3 bench/tools/check_scf_probe.py "$BASE/oxtb-scf-probe" "$NEW/oxtb-scf-probe" --large
# Only after the comparison passes; use a fresh output directory per variant.
taskset -c 6 python3 bench/tools/decision_gate.py --plan bench/gate-d5.json \
  --baseline "$BASE/oxtb" --candidate "$NEW/oxtb" --output bench/results/d5-chol-evd
```

`check_scf_probe.py` requires Python 3.10+. Without `--large` it compares
the twelve built-in records. The Fortran probe also accepts one neutral,
closed-shell XYZ instead. Its JSON Lines arrays use Fortran order (xyz per
atom, orbital per channel, density row then column then channel); occupations
and density in a single restricted channel include both spins. Do not time
this diagnostic executable: it performs additional dense checks and writes
full matrices. Use the separate CLI gate for timing.
