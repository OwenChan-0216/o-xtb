# D7: column reuse in the g-xTB analytic Hessian

The comparison is **analytic against analytic**, not against the default
numerical Hessian, not against an external program and not between different
accuracy settings. The analytic path still uses local four-point stencils.

## Scope and reproduction

The explicit term is evaluated by column. For a fixed column `y`, the four
local displacements depend on `y` but not on the contracted row `x`. Store
the integral partial derivatives at those nodes and recompute each contraction
with the actual `x` and mixed charge and coordination-number derivatives. The
moment cache covers all ten components. H0 keeps only the overlap component
and its five partials. The separate ACP projectors are not cached. Central
primitive screening, all ordered pairs, the single converged reference, the
response solver and the dipole and mode analysis are unchanged.

One workspace is local to one column. At M AOs the two dominant payloads
are `200 M²` and `24 M²` real numbers; the full limits including keys and
shell-pair flags are 16 and 8 MiB respectively. Above each limit that group
uses the original computation. There is no claimed gain for large bases.

Use the same compiler, build recipe and machine for both executables. The
frozen reference is `dadefac` (0.7.9), not an installed 0.6.0 binary.
The registered [plan](gate-d7.json) is SHA256
`7e4eb305bc7cefd8f85a70d30ad65ff9661697aedaeb59d68e2a7dfb5755401b`.
The [C-E gate](performance-decisions.md) compares both target geometries
separately, with one untimed-for-statistics warmup pair followed by seven
alternating pairs, on one allowed CPU. For example with logical CPU 6:

```bash
taskset -c 6 python3 bench/tools/decision_gate.py --plan bench/gate-d7.json \
    --baseline /path/to/reference/oxtb --candidate /path/to/candidate/oxtb \
    --output bench/results/d7-first
```

## Registered results

Linux, GNU Fortran 12 `-O2`, dynamic OpenBLAS, OMP and BLAS at 1, logical
CPU 6. Two separate runs of the same plan after the build/test load ended.
Times are process wall medians (ms). Reduction is the median of paired
percentages, **not** computed from the two displayed medians. Brackets show
the paired bootstrap 95% interval. RSS is the median Linux `wait4` peak in
KiB; the last column shows paired median growth / shift between medians.

| Run | Geometry | Before → after (ms) | Reduction [95%] | MAD (pp) | RSS before → after | RSS change (%) |
|---|---|---:|---:|---:|---:|---:|
| 1 | Water | 257.86 → 169.16 | 34.40% [33.18,35.75] | 1.22 | 12288 → 12160 | −1.04 / −1.04 |
| 2 | Water | 263.31 → 177.83 | 32.39% [26.33,39.86] | 6.06 | 12160 → 12160 | −1.04 / 0.00 |
| 1 | Methanol | 3846.29 → 2360.23 | 38.34% [38.01,38.64] | 0.30 | 12288 → 12544 | +3.16 / +2.08 |
| 2 | Methanol | 3809.50 → 2416.88 | 37.60% [36.29,38.85] | 1.26 | 12160 → 12544 | +3.16 / +3.16 |

Both targets cleared the 10% time and 5% RSS thresholds in both runs.
All 64 invocations including warmups had matching observations within each
geometry. The lightweight process monitor forks after imports to reduce its
inherited RSS floor; samples at or below that floor are not eligible. The
cache is retained for the analytic source on the evidence here and below.
These two sizes do not establish an asymptotic scaling law or make the
analytic source faster than numerical differentiation.

## Scientific controls

- For H₂O and triplet O₂ at 0 and 15,000 K, bent HCN and methanol, the
  unsymmetrized Hessian, explicit and response contributions, dipole
  derivatives, residuals and asymmetry matched the reference at all printed
  digits (`es27.18e3`). Against independently reconverged cold gradients,
  maximum Hessian error was 3.0190e-9 Eh/bohr². Maximum raw asymmetry was
  2.7735e-12 Eh/bohr² and maximum dipole derivative error 6.6172e-10 e.
- Separate opt-in profile runs on H₂O, O₂, bent HCN, NH₃, methanol and
  ethane matched every numeric output exactly, with unchanged SCF histories,
  CG iterations, response columns, ordered pair counts and phase call counts.
  Methanol still evaluates 324 ordered pairs and ethane 576.
- `gxtb-explicit` compares all eight terms against uncached calls, including
  changed directions, geometry and density. Corrupting a cached H0 overlap or
  a cached moment derivative independently failed the reuse assertion. Reducing
  both payload limits to one byte in a separate test build passed the same
  probe. Neither mutation is in the product.
- All 29 extended cases had identical observations across builds (27 positive,
  two expected refusals). The separate Hessian acceptance tests cover modes,
  the ammonia saddle and both IRC endpoints. These checks are independent of
  the timing threshold.
