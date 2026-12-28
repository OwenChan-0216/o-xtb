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

## Optimizer registration and ANC reuse

Since 0.7.2, `src/landscape/types/settings.f90` registers each optimizer by
**family and engine ID**. A numeric ID alone is ambiguous: ID 1 means SD in
Landscape and ANCopt in the native driver. The CLI resolves canonical names
and aliases through this registry. The Landscape driver looks up the record
once per minimization, then uses the engine ID and step policy for direction
and trust-region handling. The remaining fields describe the method's own
implementation, not user-selectable combinations of independent strategies.

The source does not implement one interchangeable “optimizer” behind these
names. `--opt` and `--ohess` without a native engine route to Landscape;
`--opt --method lbfgs` is Landscape L-BFGS, while `--method ancopt` (`rf`),
`lancopt` (`l-ancopt`), `fire` (`inertial`) and `pbc_lbfgs` select native
engines. Direct `--lopt` uses `--lopt-engine` (`sd`, `cg`, `lbfgs`, `bfgs`,
`diis`, `rfo`). These are real method distinctions, not aliases for the same
numerical kernel (`src/prog/main.F90`, `src/relaxation_engine.f90`,
`src/landscape/optimize/driver.f90`).

| Strategy axis | Native ANCopt / L-ANCopt in source | Landscape minimizer | Reuse boundary |
|---|---|---|---|
| Coordinates | ANCopt builds an approximate normal-coordinate (ANC) basis from a projected Lindh model Hessian (or a requested Hessian file), diagonalizes it, and optimizes in that transformed basis. L-ANCopt is a low-memory native implementation, not Cartesian suite L-BFGS. | `landscape_optimize_model` stores a flat Cartesian `3N` vector in bohr. Its objective receives that vector; no ANC transformation is applied. | Share geometry/result handoff and coordinate utilities only where units/order match. Reusing the native ANC basis would change the suite coordinate model and is not a drop-in abstraction. |
| Preconditioning | The model-Hessian eigenvectors define ANC coordinates; diagonal curvatures are bounded by native `hlow`/`hmax` and their inverses seed the native L-BFGS step. The model/basis is regenerated at ANC macro-cycle boundaries. | SD and CG derive directions from gradients/history; L-BFGS uses correction pairs and a clamped scalar `gamma`; BFGS can start from identity-like `hlow*I` or the optional model Hessian; RFO uses its supplied Hessian with a positive-curvature floor. These are separate choices, not one common preconditioner. | Hessian/model acquisition and provenance are possible service seams. Do not equate ANC's transformed diagonal preconditioner with Landscape's Cartesian Hessian, nor silently substitute one for another. |
| Direction | The native ANC/L-ANC path transforms the Cartesian gradient to ANC coordinates and uses the native L-BFGS/RF machinery there. FIRE instead evolves velocities with its own inertial update. | Six distinct direction implementations are dispatched in `optimize/driver.f90`; BFGS/DIIS/RFO failures can fall back to steepest descent, which is recorded. | A typed direction interface may be shared as plumbing; direction formulas, state and fallback rules must remain method-owned. FIRE is not an ANC direction. |
| Step length / acceptance | Native ANC relaxation limits each ANC component by its `maxdispl`, applies its own micro-cycle/rebuild logic, and has native acceptance/electronic-state behavior. L-ANCopt has its own low-memory loop; FIRE has its own time-step/velocity controls. | Non-RFO directions are clipped by Cartesian vector norm to `max_displ`; when enabled, Armijo backtracking halves the trial length. Without line search, a trial is accepted only if energy does not rise. RFO uses a trust radius, compares actual/predicted decrease and updates the radius; repeated rejection can invoke SD fallback. | Share validation/reporting of step limits only with explicit semantics. A scalar “step size” abstraction cannot erase component-wise ANC clipping, Armijo versus energy-only acceptance, RFO trust control, or FIRE dynamics. |
| Constraints | Native ANCopt projects translations/rotations or fixed atoms while constructing its reduced coordinate space; the exact fixed-atom variable count is handled in the native optimizer. | The calculator zeroes fixed-atom gradients, and accepted directions are explicitly projected so `$fix` atoms do not move, including Hessian-based RFO. Band searches and IRC reject `$fix`; not every suite task has the same constraint contract. | Share the fixed-atom source/mask and verified projection primitive where semantics agree. Do not share an assumption that every algorithm/task supports the same constraint set; Hessian probes and accepted steps have different rules. |
| Stop criteria | Native ANC/L-ANC convergence is based on energy-change and gradient thresholds in their native coordinates/logic; the shown ANC relaxation requires both and also has native cycle limits/rebuild behavior. It does not require Landscape's four final-step tests. | Landscape requires all configured tests: absolute energy change, maximum and RMS Cartesian gradient, and (for accepted steps) maximum and RMS Cartesian displacement. It also has a step budget and a stagnation exit; a rejected step does not pass merely because its zero displacement is small. | Share threshold configuration/report formats only as data plumbing. Keep per-algorithm stopping predicates and nonconvergence outcomes distinct; do not force ANC onto Landscape's numerical standard. |

The shared interface is **registration plus explicit strategy contracts**,
not replacing ANCopt internals with the suite driver or claiming a shared
algorithm. Calculator evaluation, method identity, common diagnostics, budgets,
constraint masks and result reporting can be coordinated incrementally, but
only when a caller retains its own coordinate basis, preconditioner/direction,
step acceptance, constraints and stopping rule. In particular, native ANCopt's
approximate normal coordinates are a real implementation feature that can
inspire a separately tested strategy, not a reusable policy currently exposed
by the Landscape minimizer.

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

#### Hessian source and projection are part of the route

Native `--hess` accepts `--hess-source numerical|analytic|response`; numerical
remains the default. Analytic and response require g-xTB 2.0.1, no
fixed/frozen atoms, ODLR disabled and one Hessian worker. These native routes
include dipole IR intensities; Raman is unsupported. Their SCC accuracy
defaults to `1e-7`, overridden by explicit `--acc`. Suite `--ohess` also accepts
`--hess-source`, but retains suite zero-placeholder IR/Raman intensity output.

The suite Hessian source defaults to `numerical` (including `--lvib` and the
frequency half of suite `--ohess`). Suite tasks that consume a Hessian expose
`numerical`, `model`, `file`, `analytic` and `response` through their
`--l*-hessian` option. `model` is the Lindh-D2 model; `file` reads a named
TURBOMOLE-format Hessian. A source is only used when the selected algorithm
requests a Hessian: for example, `--lopt` uses it only with RFO, and dimer is
first-derivative-only. `--l*-hessian-file` is consumed only with source `file`.

Analytic and response suite sources require g-xTB 2.0.1, no fixed/frozen atoms,
ODLR disabled and one Hessian worker. Their SCC accuracy default is `1e-7`,
with explicit task-specific `--l*-sccacc` taking precedence over explicit
`--acc`. Suite `--lvib` and suite `--ohess` retain zero IR/Raman intensity
placeholders even when these sources are selected; they are not computed
intensities. For the suite numerical provider, central differences use a 0.005
bohr default displacement and 0.3 displaced-point SCC accuracy, form gradient
differences for Cartesian columns (6N displaced single-point evaluations), and
symmetrize the matrix. Native and suite Hessian/projection implementations are
distinct, so results need not be byte-for-byte identical.

The two `hessian` files are **not raw finite differences**. For a nonlinear
molecule without constraints, both paths normally project translations and
rotations in mass-weighted coordinates, then write the Cartesian matrix.
The suite handles linear molecules separately by classifying rigid modes;
the native route uses `projectHessian`. Compare raw matrices before projection
at the calculator boundary, then compare frequencies and mode subspaces under
the same projection. For nonstationary geometries, match displaced-point SCF
accuracy and reference state before attributing any discrepancy to projection.

`$fix atoms:` and `$fix freeze:` must not be conflated. The suite's supported
frozen-atom mask is based on `$fix atoms:`. Calculator gradients for those
atoms are zero, but a displacement can still probe a fixed coordinate. Do not
assume that mixed derivatives vanish after symmetrization. Accepted optimization
geometries keep fixed atoms in place. The suite vibration task
does not implement native `$fix freeze:` semantics. Native `--hess` uses the
native freeze handling, so results with either `$fix` form need route-specific
interpretation. Separately, suite TS bands and IRC reject `$fix`; that does
not imply the same restriction for single-ended searches or optimization.

Suite restart policy is its own setting (default `off`; alternatives `pin`
and `warm`). In suite numerical Hessian construction, each positive and
negative displacement starts from the same incoming wavefunction, rather than
from the preceding displaced point. This controls the differentiation sequence;
it does not establish equivalence to native restart behavior or mean that all
other task state is reset. Use isolated working directories for comparisons,
particularly when stale restart files or overlapping output names are present.

Since 0.7.3, **both native and suite `--ohess` stop on optimization failure**.
A nonconverged optimization does not start a new frequency analysis. Existing
files from earlier jobs may still be present: check the exit status and use a
fresh directory. The standalone native `--opt` exit convention is unchanged.
A successful optimization does not guarantee successful frequency analysis:
source/file errors and vibration-analysis failures still terminate the chain.
The task bridge and exit/status reporting are in `src/prog/main.F90`; do not
infer success merely from a generated file.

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
