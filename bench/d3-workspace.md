# D3: one workspace per cold g-xTB gradient

A cold g-xTB calculation used to prepare geometry, basis and AO moments
once for SCF and again for its gradient. The gradient now consumes the
converged call's basis and moments by ownership transfer, along with the
same geometry data. No data survives into the next call. Standalone
`gradient_functional` still builds its own inputs. Neither `--sp` nor
`--grad` skips a gradient: single points report its norm, including the
existing fixed-atom projection.

The SCF reuses the seven electrostatic matrices after their scalar and spin
contributions have been read. This avoids materializing a separate 16-matrix
Fock decomposition on each iteration. Both original sum ranges, the 14
energies and all finiteness checks remain. `evaluate_fixed` still returns
all 16 matrices for diagnostics and response validation. The H0 gradient
uses the overlap already computed by the integral derivative pass (not its
origin-dependent dipole or quadrupole). ACP stores one projector's partials
until contraction, at most `4 × 7 × nao` doubles. The moment contraction
requests derivatives only. Screening, charge response, SCF mixing and
convergence criteria are unchanged.

## Paired cold CLI results

Baseline `051cd2b`, GNU Fortran 12.2 Release `-O2`, dynamic OpenBLAS,
Linux x86-64, Core Ultra 7 155H, pinned CPU 6, one thread. Run twice with
separate output directories and the two binaries built with identical flags:

```sh
taskset -c 6 python3 bench/tools/decision_gate.py --plan bench/gate-d3.json \
  --baseline /path/to/before --candidate /path/to/after --output bench/results/d3-1
```

Each trial used one warmup and 11 alternating measured pairs per input.
Times are separate medians; reductions are medians of paired percentages.
RSS columns show paired change and shift of medians (positive means growth).

| atoms / trial | ms before → after | reduction | MAD, pp | 95% paired bootstrap | peak RSS change / shift |
|---|---:|---:|---:|---:|---:|
| 12 / 1 | 12.48 → 11.06 | 10.52% | 7.61 | 4.28–22.59% | +1.16% / +2.33% |
| 12 / 2 | 12.69 → 11.57 | 12.28% | 3.81 | 5.85–15.65% | +1.12% / +1.15% |
| 24 / 1 | 34.49 → 29.81 | 13.28% | 2.79 | 11.04–17.93% | −1.13% / −1.13% |
| 24 / 2 | 34.84 → 30.13 | 13.88% | 1.53 | 12.69–16.03% | −1.15% / −1.18% |

Both trials returned `review`. The preregistered target was 5% with a 3%
RSS budget. Because the final change also reuses Fock and shell intermediates,
we additionally require the complex-change 10% median threshold. Every
interval excludes zero, but the short 12-atom case is noisy. This measures
the combined change, not individual gains or a speedup for other tasks.

The initial monitor's resident footprint sometimes exceeded the small job's
peak (`incomplete`). Avoiding the `pathlib` import in the private launcher
reduced that footprint; the `wait4` floor check was not relaxed. An earlier
candidate without overlap reuse failed the second 12-atom trial (7.98%,
not all pairs positive). It was not accepted. No samples were dropped from
the two final trials.

## Checks and rollback

- All 96 final processes, including warmups, agreed exactly on recorded
  scientific observations within each input. The tighter profile probe gave
  byte-identical results and the same 14/15 SCF iteration histories excluding
  elapsed time. The redundant gradient basis and moment sections disappeared.
- Compare both spin channels against the full diagnostic tensor on the 108
  fixed-density fixtures, and derivative-pass overlap against ordinary overlap
  for s through f shells. Omitting the dispersion slot or reversing the overlap
  transform sign fails these tests.
- Separate cold SP/gradient checks covered both clusters, water, triplet O2,
  ammonium and methanol plus tight water optimization. Six analytic Hessian
  probe cases matched at zero numeric tolerance. The extended manifest has
  32 successful cases and two expected refusals.
- Revert the optimization if any decomposition, electronic state, gradient,
  screening boundary or standalone functional changes, or if the benefit or
  memory budget fails to reproduce. Do not replace a gradient with energy only.
