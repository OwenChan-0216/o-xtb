# CLI dispatch and compatibility

This page records the path a command actually takes through the 0.6.1 source, not a promise that every accepted combination converges. It is for maintainers deciding what can be shared and what must remain distinct. “Accepted”, “dispatched”, and “numerically successful” are separate claims. The central routing is in `src/prog/main.F90`; option parsing and help are not themselves the task implementation.

## Capability preflight since 0.7.1

The main CLI checks unsupported g-xTB options before reading molecular input.
After geometry and xcontrol are available, it checks the selected calculator,
task, periodicity and fixed atoms before constructing the calculator. In
particular, a band or IRC calculation with `$fix` fails before the initial
single point. A native periodic GFN1/GFN2 request is not redirected to tblite.
With tblite enabled, explicit `--tblite --sp` on the quartz example still works
for both methods; this does not enable periodic Landscape tasks.

`oxtb --help --methods` shows calculator capabilities and task requirements;
`oxtb --help --periodic` shows the PBC and stress columns. **Unknown** means
that the central check defers to the selected backend, not that the request is
supported. A **yes** identifies an available capability, not guaranteed
convergence. `src/prog/capabilities.f90` owns these declarations. File-specific
input validation, optional properties and calculator-level safeguards remain
in their respective readers and implementations.

## Routing map

The ordinary executable first parses the input geometry and options into the historical run type (`set%runtyp`). `--method` on `--opt`/`--ohess` is separately resolved as a native engine selector. `effective_landscape_task(runtyp, native_engine)` is the pivotal mapping:

| CLI request | Effective route | Owner / important distinction |
|---|---|---|
| `--sp` / `--scc`, `--grad` | Native main-program task | Calculator-specific energy/gradient and native property/output path. |
| `--opt` or `--ohess`, no native `--method` | Landscape `lopt` | The legacy run type is mapped to suite minimization. `--opt --method lbfgs` also means Landscape L-BFGS. |
| `--opt --method ancopt` (`rf` alias), `lancopt` (`l-ancopt` alias), `fire` (`inertial` alias) | Native optimizer | Native coordinate/constraint behavior and `$opt` xcontrol contract. These are not Landscape algorithms. |
| `--opt --method pbc_lbfgs` | Native periodic optimizer | Specific native route; not evidence that other methods support PBC. |
| `--ohess` with native engine | Native optimization then native frequency call | Preserves the native two-stage path. |
| `--ohess` without native engine | Landscape `lopt`, then Landscape vibration chain | `landscape_ohess_chain` explicitly models second-stage frequencies. It is not merely an alias for `--lvib`. Optimization failure must not be reported as successful frequency analysis. |
| `--lopt` | Landscape minimization | Direct suite entry; `--lopt-engine` chooses SD/CG/L-BFGS/BFGS/DIIS/RFO. |
| `--lscan` | Landscape scan | Separate scan settings/coordinate grammar and relaxed/rigid modes. Does not execute `$scan`. |
| `--path` | Native metadynamics path | Searches toward a product structure; not a NEB implementation or alias. |
| `--lts` | Landscape TS/path task | Single-ended PRFO/B-PRFO/dimer and band/path algorithms (NEB etc.) are distinct algorithms under one task entry. |
| `--lirc` | Landscape IRC | Suite integrator and path/restart state, not a native optimizer. |
| `--hess` | Native numerical Hessian / frequency route | A direct Hessian task, no geometry optimization. |
| `--lvib` | Landscape vibration task | Hessian provider and frequency processing; no optimizer engine. |
| `--md`, `--bhess`, `--omd`, `--mdopt`, `--screen`, property run types | Native run-type dispatch | No general Landscape counterpart is implied. `--mdopt` and `--screen` have their own input-file dependencies. |

The suite dispatch enumerates suite run types separately from native run types. It also drives suite-only checks, output suppression/bridging, the `--ljson` task metadata and budget mapping. `--cycles` only bridges to a suite task's step budget; suite `--lvib` has no step budget. Do not broaden a route based only on a spelling accepted by the parser.

## Real overlap, real differences

| Area | Keep separate | Candidates for shared maintenance (not a claim already unified) |
|---|---|---|
| Calculator and SP/gradient | Hamiltonian, electronic state, calculator capabilities, numerical conventions | Input/state handoff, task result model, counters and common diagnostics |
| Optimization | Native ANCopt/L-ANCopt/FIRE/PBC-LBFGS algorithms, their xcontrol and compatibility; suite SD/CG/L-BFGS/BFGS/DIIS/RFO | Capability preflight, explicit method/engine reporting, budgets and comparable failure summaries |
| Scanning | Legacy `$scan` runs on a native optimization route such as `--opt --method ancopt`;  `--lscan` has its own coordinate, mode, restraint and result settings | Public constraint utilities, result descriptions and documentation, after semantics are demonstrated equivalent |
| Hessian/frequencies | Native `--hess`; suite `--lvib`; `--ohess` is optimize-then-vibrate; distinct providers/projections and historical side effects | Displacement scheduling, frozen masks, provenance, common output service, while keeping numerical/model/file providers explicit |
| TS/paths/IRC | PRFO/dimer versus band methods; IRC integrators and path state | Endpoint/restart setup and common convergence reporting, not algorithm identity |
| MD, properties, standalone commands | Native tasks and independent subprograms with no suite equivalent | Capability declarations, output naming and error conventions |
| Structured output | `--json` is legacy `xtbout.json`; `--ljson` is versioned landscape JSON | Common collection of actual method, geometry, energy and effective settings; do not merge formats silently |

## The compatibility traps are deliberate

### `--opt` / `--ohess` and `--method`

No explicit native engine means suite minimization for `--opt` and `--ohess`; it does **not** mean native ANCopt. Under these flags, `lbfgs` is suite L-BFGS, while `lancopt`/`l-ancopt` select native L-ANCopt. Explicit native engine selection preserves the native route. `--lopt` is the unambiguous suite-specific entry and uses `--lopt-engine`; do not combine `--opt` with `--lopt-engine` as if they were one interface. `--method` is not a generic backend selector for every task.

The suite refuses xcontrol `$opt` because it would otherwise be an ignored knob; native ANCopt continues to consume the block. Existing checks also reject suite use of `$scan` and periodic geometry before calculation. A switch to another method is not automatic. Preserve error/status and output behavior when changing this dispatch.

### `$scan` versus `--lscan`

`$scan` runs through the native optimization driver, for example via `--opt --method ancopt`. Its coordinate definitions, force constants, sweep order and `xtbscan.log` conventions belong to that driver. The Landscape scan is explicitly `--lscan` with `--lscan-*` coordinates/settings and writes suite scan results. Suite-run `$scan` is refused with an actionable message; it must not silently return an ordinary optimization. These are overlapping user goals, not interchangeable input formats or algorithms.

### `--hess`, `--lvib`, `--ohess`

`--hess` asks the native route for Hessian/frequencies; `--lvib` asks the suite's vibration task; `--ohess` first optimizes and then performs frequency analysis on its selected engine route. Task-specific `--lvib-*` settings belong to `--lvib`; for fine control after optimization, use two runs on the optimized geometry rather than assuming `--ohess` accepts every vibration setting. The routes write overlapping historical names (`hessian`, `vibspectrum`, `g98.out` and related files), so use separate working directories when comparing them. File existence alone does not identify which route created a result.

### Geometry paths and independent commands

The ordinary CLI accepts a geometry path and options; preserve this positional form and its input conversion/default resolution. Namespace-aware names may be prefixed, but legacy text/result names are not globally renamed. In particular, test existing files and namespace collisions before changing ownership.

`info`, `thermo`, `topo`, `dock`, and `ir` are selected as first-argument standalone subprograms and have independent parsers. They do not pass through the main calculation dispatch: main-command flags and method support cannot be inferred for them. Keep their invocation/help/output contracts independent unless a separate migration is approved.

## Constraints, state, and output ownership

- Geometry, charge, spin and calculator settings enter through the main parser, then task settings are populated and handed to the selected native or suite task. The suite and native settings are not interchangeable; avoid leaking suite defaults into native semantics.
- `$fix` constraints have algorithm-specific contracts. Suite accepted steps keep fixed atoms fixed for supported optimization/scan/single-ended search cases, but band path searches and IRC with `$fix` are rejected. A finite-difference probe can move a fixed coordinate even when accepted geometries cannot. Do not generalize “fix supported” across tasks.
- Restart state is not one thing: electronic restart file, in-memory geometry/cache, optimizer state and per-image/path state have different owners. Suite restart policies do not establish equivalent native restart behavior. Hessian displacements and path images require controlled, isolated electronic state; test ordering and stale files.
- Native and suite tasks intentionally share legacy output spellings in several places. `--namespace` applies where implemented, not as a guarantee that every external/standalone writer is namespaced. `--ljson` writes versioned `landscape_<task>.json`; `--json` writes the distinct historical `xtbout.json`. Keep formats separate and verify actual task/method/convergence fields.
- Typical ownership map: native optimization `xtbopt.xyz`/`xtbopt.log`; suite scan `xtbscan.log`; suite TS/path `xtbts.*` and path files; IRC `irc_*.xyz`/`irc.log`; native and suite vibration routes share Hessian/spectrum files. Existing-file cleanup and failure-path ownership are part of compatibility, not incidental housekeeping.

## Boundaries not represented by a simple flag table

- Native periodic GFN1/GFN2 are rejected in this build; suite tasks reject periodic systems. GFN-FF has a measured native periodic `pbc_lbfgs` positive case; a GFN0 quartz run entered but did not converge. Optional tblite changes available backend routes only when built and explicitly selected; it is not a silent fallback.
- g-xTB is a separate calculator with a narrower contract (isolated molecules, cold SCF and supported analytic-gradient/numerical-Hessian suite work). Native optimizers, periodicity, solvation, electronic restart and some properties are rejected or unavailable. Accepted flags do not imply calculated observables: g-xTB IR/Raman intensity placeholders must not be represented as physical zero measurements. Check exact built feature/property support.
- Property flags may trigger independent native calculations/writers, and some requests are method-limited. A requested property, a property the backend can calculate, and an actually produced value are distinct states. ODLR help recognition, for example, is not an implementation guarantee.
- Independent commands and optional backend/build features are outside the central native-versus-Landscape task mapping. Maintain explicit capability and build gates instead of routing by name similarity.

## Retain / integrate checklist for B0

**Retain:** all scientific algorithms and their distinct convergence criteria; native ANCopt family and xcontrol compatibility; `$scan` grammar/output; Landscape scan grammar/output; native `--hess`, suite `--lvib`, and the two-stage semantics of `--ohess`; distinct TS, band and IRC methods; native-only MD/property/independent command paths; legacy JSON format.

**Integrate incrementally:** one capability preflight keyed by calculator × task × boundary × conditional inputs; clear engine/task reporting; shared accepted-geometry constraint primitives only where numerical semantics match; Hessian displacement scheduling and output/provenance services without erasing provider/projection choices; result/state ownership and failure reporting; tests that compare old/new routes on success, deliberate rejection, nonconvergence and file collisions. Never migrate all entry points at once.

## Reproduction / observed checks

Source inspection: `src/prog/main.F90` (`effective_landscape_task`, `landscape_is_suite_run`, suite guards and dispatch), `src/set_module.f90`/`src/xhelp.f90`, and the task implementations under `src/landscape/`. This is direct 0.6.1 working-tree behavior, not a universal method matrix.

A single-thread smoke check used a static Linux build in fresh temporary directories with a three-atom water XYZ and `OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1`. `--sp --norestart`, `--opt --method ancopt --cycles 1 --norestart`, `--hess --norestart`, and `--lvib --norestart` exited 0. `--opt --method lbfgs --cycles 1 --norestart` exited 1 with “maximum number of steps reached”; this is expected budget-limited nonconvergence and demonstrates why accepted dispatch is not success. This tiny smoke run is not a scientific validation or cross-backend comparison.

For maintained capability and boundary evidence, see [capabilities](capabilities.md), [output files](files.md), and [JSON output](ljson.md). Before changing dispatch, compare old and candidate routes on the same success, rejection, nonconvergence and file-conflict cases, including numerical result, method identity, exit status and outputs; explain or revert unexplained changes.
