# Capabilities and limits

Use `oxtb --help --methods` to choose a calculator and `oxtb --help --periodic`
to check the boundary conditions. See [CLI dispatch and compatibility](dispatch.md)
for the distinction between native and Landscape task routes. A flag being accepted is not proof that a method
converges or that every backend/task combination works. Status labels mean:

- **Verified** — covered by a named repository test or a reproducible run below.
- **Limited** — the route exists, but the listed scope or result is narrower
  than a general support claim.
- **Rejected** — the program deliberately errors for this combination.
- **Unverified** — no general claim is made; test the exact combination before
  relying on it.

The [full command inventory](../cli/index.md) is generated from `src/xhelp.f90`;
inspect an option with
`oxtb --help --lopt-engine`, for example. `oxtb --help --all`
prints the grouped index. Do not infer support from spelling or category alone.

## Methods and backends

| Method/backend | Status and scope | Evidence / caveat |
|---|---|---|
| GFN0-xTB | **Verified** for molecular calculations; its parameter set is compiled in. | `xtb/landscape-gfn0-compiled-in`, `xtb/GFN0-xTB`. |
| GFN1-xTB, GFN2-xTB | **Verified** for molecular single points and supported molecular tasks. | `xtb/GFN1-xTB`, `xtb/GFN2-xTB/GBSA`, and the landscape task tests below. Native periodic GFN1/GFN2 are **rejected** (see PBC). |
| GFN-FF (`--gfn ff`) | **Verified** for molecular runs; **verified limited** periodic optimization with native `pbc_lbfgs`. | `xtb/GFN2-FF`, `xtb/GFN2-FF/xcontrol`; quartz PBC example below. |
| g-xTB (`--gxtb`) | **Limited** to isolated molecules (H–Lr), cold SCF, analytic gradients, numerical Hessians and Landscape tasks. Serial numerical `--lvib` also supports `--lvib-restart pin --lvib-sccacc 1e-7`. Native optimizers, warm starts, restart files, solvation and periodic systems are **rejected**. | `o-xtb/gxtb-cli`, `o-xtb/gxtb-pes-opt`, `o-xtb/gxtb-pes-reaction`, `o-xtb/gxtb-pes-guards`. |
| tblite | **Optional build backend**. Periodic GFN1/GFN2 calculator requests require `--tblite`; this is not evidence that tblite is enabled in a particular binary. | Check the build configuration and test the actual input. Without the optional backend, the request cannot run. |

The ordinary method selector is `--gfn 0`, `--gfn 1`, `--gfn 2`, or `--gfn ff`;
`--gxtb` selects a separate calculator and conflicts with `--gfn`. A backend
choice does not silently fall back to a different Hamiltonian.

## Tasks and optimizer routes

| User task | Entry point | Status / distinction |
|---|---|---|
| Single point / gradient | `--sp` (or `--scc`), `--grad` | **Verified** native calculator routes. |
| Native optimization | `--opt --method ancopt` (alias `rf`), `lancopt` (alias `l-ancopt`), or `fire` (alias `inertial`) | **Verified** native optimizers; preserve their native behavior and xcontrol compatibility. `--opt` alone is routed to the Landscape optimizer, not native ANCopt. |
| Landscape optimization | `--lopt`; also `--opt` without a native engine and `--opt --method lbfgs` | **Verified** molecular minimization with `sd`, `cg`, `lbfgs`, `bfgs`, `diis`, or `rfo` (`--lopt-engine`). |
| PBC optimization | `--opt --method pbc_lbfgs` | **Limited** native route; the demonstrated positive case is GFN-FF. It does not make native periodic GFN1/GFN2 supported. |
| Relaxed/rigid scan | `--lscan` with scan settings | **Verified** suite task; run-type tests include `xtb/landscape-scan-cli` and `o-xtb/landscape-scan`. Legacy `$scan` remains a native `--opt --method ancopt` route; it is not the Landscape scan interface. |
| Transition-state search | `--lts --lts-method prfo\|bprfo\|dimer` | **Verified** single-ended saddle methods. |
| Reaction path | `--lts --lts-method neb\|cineb\|autoneb\|string\|gsm` | **Verified** suite implementations; algorithm tests include `o-xtb/landscape-path`. This is not a promise of convergence for arbitrary endpoints. |
| IRC | `--lirc --lirc-method gs\|hpc\|lqa\|eulerpc` | **Verified** suite implementations; `o-xtb/landscape-irc`. `$fix` with IRC is rejected. |
| Hessian / frequencies | `--hess`, `--lvib`; `--ohess` optimizes then computes frequencies | **Verified** on covered molecular cases. Native `--hess` accepts `--hess-source numerical|analytic|response`; analytic/response are g-xTB-only and include dipole IR intensities. Suite `--lvib` and suite `--ohess` can select suite Hessian sources, but their intensity entries remain zero placeholders. Do not assume `--ohess` produces frequencies after an optimization failure. |
| Molecular dynamics | `--md` | Native task; **limited** here to the ordinary supported calculator/build path. No claim that Landscape algorithms replace MD. |
| Other native run types | `--bhess`, `--omd`, `--mdopt`, `--screen` | **Limited**: `--mdopt` reads `xtb.trj` and `--screen` reads `xtbscreen.xyz`. Other calculator combinations are **unverified** here. |

`info`, `thermo`, `topo`, `dock` and `ir` are independent subprograms selected
by the first argument. They have their own parsers: for example, use
`oxtb dock --help` for docking. A flag in the main command inventory need not
exist in these subprograms.

The native optimizer spellings are not interchangeable: `lbfgs` selects the
Landscape optimizer for `--opt`; native L-ANCopt is `lancopt`/`l-ancopt`.
`--opt --method pbc_lbfgs` is the explicit native periodic route. `--ohess`
uses the same dispatch distinction as `--opt`. Select **one** task: use
`--opt --method lbfgs` or `--lopt --lopt-engine lbfgs`, not `--opt --lopt-engine lbfgs`.
For custom `--lvib-*` controls run `--lvib` on the optimized geometry in a
second job instead of adding those controls to `--ohess`.

## Periodic boundary conditions: a measured example

Periodic support is method- and task-specific. These examples use the
native 0.6.0 build (without tblite) and
`assets/inputs/coord/quartz.3d.coord`; the GFN-FF positive case completed in
126 steps (energy −1.501847597659 Eh). The GFN0 case entered optimization but
failed to converge after 720 steps. A non-converged run is not a successful
capability result.

```bash
# Verified positive example: native GFN-FF periodic optimization
OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 oxtb assets/inputs/coord/quartz.3d.coord \
  --gfn ff --opt --method pbc_lbfgs --norestart

# Explicitly rejected: Landscape optimization has no periodic support
OMP_NUM_THREADS=1 oxtb assets/inputs/coord/quartz.3d.coord --gfn 2 --opt

# Explicitly rejected: changing to the native optimizer does not enable
# native periodic GFN2.
OMP_NUM_THREADS=1 oxtb assets/inputs/coord/quartz.3d.coord \
  --gfn 2 --opt --method pbc_lbfgs

# Limited/non-success: GFN0 enters the native periodic optimizer but this
# quartz run did not converge; do not treat it as a supported positive case
OMP_NUM_THREADS=1 oxtb assets/inputs/coord/quartz.3d.coord \
  --gfn 0 --opt --method pbc_lbfgs --norestart
```

In this build, the GFN2 rejection message is explicit: native periodic GFN1
and GFN2 are unsupported. The optional tblite backend is a separate route.
The Landscape route also rejects periodic structures rather than silently
falling back. The GFN0 result is **limited**, not “supported and converged”.

## Constraints, Hessians, and restart state

`$fix` is the source of truth for fixed-atom constraints. Landscape accepted
steps keep fixed atoms fixed for optimization, relaxed scans, endpoint
relaxations, and single-ended `prfo`, `bprfo`, and `dimer` searches. Band
searches (`neb`, `cineb`, `autoneb`, `string`, `gsm`) and IRC with `$fix` are
**rejected**: their path coordinate/arc-length contracts are not implemented
for projected fixed-atom steps. Internal finite-difference probes can displace
fixed coordinates; accepted geometries cannot. Relevant gates include
`xtb/landscape-fix-rfo` and the `landscape` unit tests.

Landscape Hessian choices are `numerical`, `model`, `file`, `analytic` and
`response` where exposed by the task. Numerical uses central differences;
`model` uses the Lindh-D2 model and `file` reads a supplied Hessian. The
analytic and response sources are g-xTB 2.0.1-only, require no fixed/frozen
atoms, ODLR disabled and one Hessian worker. Their SCC accuracy defaults to
`1e-7`; explicit task-specific `--l*-sccacc` takes precedence over explicit
`--acc`, which takes precedence over that default. They calculate Hessians but
do not make suite IR intensity columns physical: suite `--lvib`/`--ohess`
intensity values remain zero placeholders. A source is used only by an
algorithm that requests a Hessian; for example, `--lopt` requires RFO, while
dimer and some path/integrator routes do not request one. A Hessian file is
not consumed merely because a `--l*-hessian-file` option is present: select
`--l*-hessian file` and use a Hessian-consuming algorithm.

Restart policies (`off`, `pin`, `warm`) are available on the Landscape tasks
that expose `--l*-restart`. They control electronic restart behavior, not
geometry optimization convergence. In particular, warm restart can make a
band differ from a cold/pre-cache run; do not mix restart policies within a
finite-difference Hessian or path evaluation sequence. `--norestart` disables
the ordinary restart file path and is useful for isolated reproducibility runs.

## Properties, outputs, and optional features

`--ljson` writes a versioned format-2 `landscape_<task>.json` for native and
Landscape task routes; `--json` still writes the distinct historical
`xtbout.json`. See [JSON output](ljson.md) and [output files](files.md).
`--namespace` prefixes namespace-aware output names. Text and legacy output
files keep their historical xTB names.

| Request | Scope and limits |
|---|---|
| `--grad` | **Verified** for g-xTB: `energy`, `gradient` and `.engrad`; use `--ljson` rather than `--json`. |
| `--hess` / `--lvib` | **Limited** for g-xTB: frequencies are computed but zero IR and Raman intensities are placeholders. The two routes share output names; use separate directories. |
| `--raman` | **Limited** to the supported GFN2/PTB workflow; **rejected** by g-xTB. |
| `--molden`, `--dipole`, `--quadrupole` | **Rejected** by g-xTB. Check the calculator-specific options for other methods; not every combination has been verified. |
| `--ljson` | **Verified** for g-xTB and standard GFN single points; check `provenance.method` and `converged` before consuming results. |

A successful calculation does not guarantee every property is available. The flag `--lvib-odlr` is
recognized in the CLI but its implementation is not available (the reference
marks it accordingly); do not interpret acceptance as a computed ODLR result.
Optional tblite support depends on the build. No universal property matrix
across GFN0/GFN1/GFN2/GFN-FF/g-xTB and every task is claimed here.

## Historical and invalid entry points

- `--opt` is a valid compatibility entry point, but it selects a Landscape
  optimizer unless an explicit native engine is selected. Use
  `--opt --method ancopt` for native ANCopt; use `--lopt` when the intent is
  specifically the Landscape interface.
- `--method lbfgs` under `--opt` means the Landscape L-BFGS engine. Use
  `--method lancopt` (or `l-ancopt`) for native L-ANCopt.
- `--siman` and `--gmd` are not registered run types in this build. Their
  historical/help spellings are not usable calculations; do not list them as
  supported tasks.
- `oxtb help` is **not** the command form for looking up an option. Use
  `oxtb --help --opt` or `oxtb --help --lts neb` instead.
