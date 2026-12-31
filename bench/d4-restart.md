# D4: projected g-xTB electronic seeds

**Decision: retain cold SCF as the default.** The opt-in mode is for
studying a fixed initial electronic state across a finite-difference (FD)
stencil. It is not a demonstrated speedup or a guarantee of the same SCF root.

```sh
# Separate working directories: both commands write hessian and vibspectrum.
oxtb input.xyz --gxtb --lvib --lvib-sccacc 1e-7 --lvib-restart off --ljson
oxtb input.xyz --gxtb --lvib --lvib-sccacc 1e-7 --lvib-restart pin --ljson
```

`pin` requires the serial numerical provider, no ODLR, and a positive
`--lvib-sccacc` at most `1e-7`. Both commands compute a reference gradient.
The second also runs one cold SCF at the displacement accuracy, for a total
of `6N+2` engine evaluations instead of `6N+1`. Every displacement receives
the same read-only center. No displaced state is committed. Projection or
SCF failure is an error, not a reason to retry silently with a cold guess.
Check the electronic state before interpreting frequencies, especially for
near-degenerate systems. Compare to `off` at the **same** accuracy.

## Ownership and projection

`xtb_gxtb_restart::gxtb_snapshot` is an explicit value owned by the caller.
Only an accepted result should be passed to `commit(env,z,xyz,charge,opts,res)`.
The snapshot validates convergence, shapes, finite state, spin, occupancies,
electron traces and identity before replacement. `read` returns a deep copy;
`clear` discards it. Coordinates are in bohr. All SCF options, including
accuracy, temperature and mixing settings, must match. The optional `seed=`
on `run_gxtb_scf` and `run_gxtb_gradient` never modifies the snapshot.

At identical coordinates the seed is the converged density. Otherwise the
code rebuilds the old and new charge-dependent q-vSZP bases. For each spin
it solves `S(new,new) X = S(new,old) C(old)` and reorthogonalizes occupied
columns twice in the new metric, in orbital order. The initial density uses
the original occupations (including fractions). Trace and rank checks
precede the target Fock build. The target solve owns new mixing history,
energies, occupations and gradient densities. This is not coefficient copying.

Keep distinct snapshots per image and IRC direction. A line search must not
commit a rejected trial. The internal tests exercise independent streams;
the CLI does **not** enable trajectory restarts, automatic warm starts,
file persistence, host `TRestart`, native Hessian restarts, or seeded
analytic/response Hessians. These need separate task-specific evidence.

## Measurements and gates

Linux x86-64, GNU Fortran Release `-O2`, single OpenMP/BLAS thread, CPU 6.
Use the commands above with `--norestart`, inputs in `bench/inputs` and
`--uhf 2` for oxygen. One warmup and seven alternating pairs per geometry,
separate processes and directories. Times include the extra central SCF.
These are exploratory a/b measurements between policies, not a C-E ranking.

| input | off / pin median ms | paired median time reduction | max printed H difference (Eh/bohr²) | imaginary modes, both |
|---|---:|---:|---:|---:|
| water | 16.87 / 17.46 | −3.43% | 0 | 0 |
| oxygen | 13.02 / 14.68 | −13.03% | 1e-10 | 0 |
| methanol | 102.27 / 105.79 | −3.45% | 1e-10 | 1 |
| water-12 | 558.49 / 560.15 | −0.25% | 7e-10 | 11 |
| water-24 | 4191.83 / 4177.14 | +0.60% | 8e-10 | 28 |

The last three are non-minimum controls (analysis completed, JSON status 1),
not successful minimizations. All 80 processes completed frequency analysis;
printed frequencies matched, and each policy reproduced its Hessian bytes
within each input. The small positive result is below the noise floor.

`o-xtb/gxtb-restart` separately compares raw, unsymmetrized columns at a
0.005 bohr step: maximum drift 9.37e-11 for water and 1.24e-10 Eh/bohr²
for triplet oxygen at 900 K (rounded up). It checks A→B→A, isolation under
reversed displacement/image/direction order, rejected commits and rank loss.
`o-xtb/gxtb-pes-guards` checks CLI constraints, actual work counts and a
poisoned restart file. Any root drift, order dependence, silent fallback or
state leak invalidates a seeded result; revert to `off` and investigate.
