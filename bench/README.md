# `bench/` — wall-clock benchmark of the PES tasks

## Reproducible single- and two-binary runs

Use Python 3.10+ (standard library) from the checkout. Supply trusted local
executables that support `--ljson` format 2. No build, download or CTest
registration is involved.

```sh
python3 bench/tools/benchmark.py --list --suite extended
python3 bench/tools/benchmark.py --exe ./build/oxtb --suite quick --runs 1 --warmup 0
python3 bench/tools/benchmark.py --baseline ./old/oxtb --candidate ./build/oxtb \
  --suite standard --runs 5 --warmup 1 --timeout 180 --output bench/results/trial-01
python3 bench/tools/test_benchmark.py
```

Suites are cumulative [manifests](manifests/). `quick` (default) runs five
methods on water, two open-shell gradients and a short optimization. `standard`
adds a 33-atom adduct, Taxol, native and Suite vibrations, a scan, ammonia
PRFO/CI-NEB/IRC and an unsupported Hessian control. `extended` adds larger
clusters, Taxol variants, a native analytic methanol Hessian and periodic
quartz including a refusal control.
See [input provenance](inputs/README.md). Repeat `--only ID` to select a
subset within a suite. `--output` must not exist; default: `bench/results/<UTC>`.

Each invocation starts in a fresh directory and home, with `--norestart`,
checkout `XTBPATH` and one OMP/BLAS thread. The wall clock includes process
startup and calculation I/O, not setup, parsing or reporting. The default is one
warmup and five measured rounds per role. Order alternates AB/BA within each
phase. Use a quiet machine and the same CPU affinity. Process startup can
dominate small cases; these are not kernel times.

- `environment.json`: machine, checkout (not binary provenance), thread controls,
  executable hashes, version probes, available linkage and exact input hashes.
- `samples.jsonl`: execution order, argv, phase, time, status and observations.
  Failed calculations retain console logs under `failures/` when available.
- `summary.csv`: per-role median and median absolute deviation in ms, excluding
  warmups. `comparison.json` and `report.md`: checks and **baseline median /
  candidate median** (>1 means faster). No ratios for a single round, a single
  executable, refusal controls or cases with failed checks.

A failed warmup, timeout, invalid result, nonconvergence or scientific drift
returns nonzero. Refusals need an error diagnostic, abnormal exit without a
signal and no result. The checks compare each ID only against itself, including
method, charge, spin, counts, energy (absolute 1e-8 Eh) and gradient components
where available (1e-7 Eh/bohr). Geometry, trajectory and vibration fingerprints
are deliberately conservative: harmless formatting, roundoff or mode sign
changes may block a comparison. Matching checks do **not** prove identical SCF
roots or replace dedicated derivative, mode-subspace and pathway validation.
There is no pass/fail threshold on timing.

## Opt-in g-xTB phase profiling

See the [0.7.7 hotspot and overhead measurements](gxtb-profile-0.7.7.md).
Two developer targets are excluded from `all` and installation. They use the
same Fortran library as the calculation, not a second implementation. The
installed `oxtb` CLI, its JSON and its Hessian defaults are unchanged.

```sh
cmake --build build --target oxtb-profile oxtb-profile-clock
build/oxtb-profile-clock
python3 bench/tools/test_profile.py build/oxtb-profile
python3 bench/tools/test_profile.py build/oxtb-profile --quick --repeat-overhead 7
root=$PWD
work=$(mktemp -d)
(cd "$work" && OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 \
  "$root/build/oxtb-profile" "$root/bench/inputs/water.xyz" analytic 0 on)
```

`oxtb-profile INPUT.xyz SOURCE UHF on|off` accepts a neutral gas-phase XYZ
and a nonnegative unpaired-electron count. Use a fresh directory per run.
For the 12- and 24-atom cold gradient comparison, see the
[D3 workspace study](d3-workspace.md) and `gate-d3.json`.
For electronic seeds see [D4](d4-restart.md). The [D5 SCF study](d5-scf.md)
provides an offline eigenpair and spin-density probe, seven independently
applicable experimental patches, and a 33/113-atom gradient gate.

Sources: `gradient`, `numerical`, `response`, `analytic`. Fixed benchmark
settings: cold start, 0 K, accuracy 1e-7, displacement 0.005 bohr where
applicable. These are **not** the defaults of every CLI task. There is no
initial CLI property pass or optimizer. Hessians use the calculator followed
by Suite mode analysis; this is not a timing of the complete native `--hess`.

- `result.dat` is a numeric comparison stream in Fortran array order: energy
  (Eh) then gradient (Eh/bohr), or mode-analysis Hessian (Eh/bohr²), dipole
  derivatives (e; numerical uses the calculator's zero placeholder) and
  frequencies (cm⁻¹). Compare on/off for the **same** source only.
- `on` also writes `profile.json`. Require `success: true`. Sections aggregate
  `calls`, `inclusive_s` and `exclusive_s` by name. Only exclusive seconds
  add to `total.inclusive_s`; the root's exclusive time is unclassified work.
  The root includes input and result I/O but not serialization of the profile,
  process startup or shutdown. The Python overhead check includes all three.
- `scf_history` lists completed iterations in order (step resets at each SCF),
  energy in Eh, mixing residual, time through the convergence check and the
  convergence flag. `metrics` contains last/max values. `counters` counts
  attempted work; failed calculations may have partial counts. Missing counters
  mean zero. With N atoms expect 6N cold displacements for numerical, 3N
  response columns for response/analytic, and 9N² ordered pairs for analytic.
- `response.mo_transforms` includes adjacent MO-space arithmetic. The eight
  explicit contributions use six timing groups: electrostatics, anisotropy,
  H0 + ACP, exchange + bond order, revD4 and Pulay. Shared calls are not
  artificially divided. `explicit.shared_setup` includes the nested base,
  first and mixed moment sections. The analytic path still uses local stencils.

The acceptance script checks five geometries, result invariance, timing sums,
work counts and failure paths. `--quick` uses water only. With repeated pairs
it discards one warmup pair and alternates order. Do not interpret a negative
measured overhead as a speedup. No timing value gates a test.

## Opt-in native GFN phase profiling

`oxtb-gfn-profile` is a separate, non-installed developer target. It runs a
single cold energy **and gradient** evaluation with the native GFN defaults,
not the full property/printing pipeline. The ordinary CLI has no new flags.
See [phase definitions and measurements](gfn-profile.md) and the
[D1 GFN0 overlap and gradient study](d1-peeq.md). For GFN-FF, see
[D2 topology and hydrogen-bond workspaces](d2-gfnff.md), including the
648- and 1029-atom cold single-point measurements.

```sh
cmake --build build --target oxtb oxtb-gfn-profile
python3 bench/tools/test_gfn_profile.py build/oxtb-gfn-profile build/oxtb --large
root=$PWD
work=$(mktemp -d)
(cd "$work" && OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 \
  XTBPATH="$root" "$root/build/oxtb-gfn-profile" \
  "$root/assets/inputs/xyz/taxol.xyz" gfn2 0 on)
```

Arguments: `INPUT METHOD UHF on|off`. Use neutral XYZ (Å) or `.coord`
(Turbomole) input. Methods `gfn1` and `gfn2` accept a compatible unpaired
count for molecules; `gfn0` and `gfnff` require 0 in this probe and also
support 3D periodic input. Run each job in a fresh directory. `result.dat`
contains energy (Eh), then gradient (Eh/bohr, xyz per atom). `on` adds
`profile.json` with the same timing convention as the g-xTB probe. Check
process status and `success` before using any results. For SCC methods the
history energy is **electronic**, not the final total energy; the residual is
the RMS mixer residual. GFN0 and GFN-FF do not run SCC.

The Python check compares every component against `--grad --norestart --ljson`,
checks timing-on versus timing-off identity, section counts, PBC and invalid
inputs. `--large` adds Taxol. For a pre-change comparison pass the old `oxtb`
as the second executable. No timings are release thresholds.

## Resource and thread studies (Linux)

`bench/tools/resource_study.py` runs one cold study per new output directory.
It needs Python 3.10+, `/proc`, `pidfd_open` and CPU affinity support. Build the
ordinary CLI and both opt-in probes above; no installation or new CLI flags are
needed. Use a separate output directory for each build, method, axis and source.

```bash
b=/tmp/ox-gx-p1  # substitute a local Release build
cmake --build "$b" --target oxtb oxtb-profile oxtb-gfn-profile
python3 bench/tools/resource_study.py --build "$b" --axis scale --method gfn2 \
    --copies 1 4 16 32 --interval-ms 1 --runs 5 --output bench/results/gfn2-size
python3 bench/tools/resource_study.py --build "$b" --axis scale --method gxtb \
    --source response --copies 1 2 4 --interval-ms 1 --output bench/results/response-size
for axis in omp blas wait limit; do
    python3 bench/tools/resource_study.py --build "$b" --axis "$axis" --runs 5 \
        --output "bench/results/gfn2-$axis"
done
python3 bench/tools/resource_study.py --build "$b" --axis workers --runs 5 \
    --input examples/structures/anthracene_maleic_anhydride/product.xyz \
    --output bench/results/gfn2-workers
python3 bench/tools/test_resource_study.py "$b"
```

- `scale` uses the profiling executables, one thread and a common prefix of a
  4 Å water grid. Choose 1, 2, 4, 8, 16 or 32 copies. Start analytic Hessians
  with `--copies 1` and estimate a budget before increasing size. Compare
  only within one method and task. The g-xTB probe has tighter SCF settings
  than the CLI. `root_ms` is internal probe time, not end-to-end latency.
- `omp` and `blas` run CLI gradients, holding the other layer at 1. `wait`
  compares ACTIVE and PASSIVE at the fixed OMP budget. `limit` holds the
  pre-start BLAS pool at the budget and varies only `--blas-threads`.
  `workers` runs numerical `--lvib` with both inner libraries at 1. Defaults:
  Taxol for GFN gradients, water for workers and g-xTB. Override with a neutral
  singlet `--input FILE.xyz`. Default levels 1/2/4/8 are trimmed to allowed
  logical CPUs. `--budget N` selects the first N allowed CPUs for **all** rows;
  use `taskset` to specify the mask. `--counts` selects explicit levels.
- Each invocation writes `environment.json`, `samples.jsonl`, `summary.json`
  and failed console logs. Probe `--version` is unsupported; the sibling CLI
  version, if present, is separately identified. `readback` is parsed from
  actual output; null means unavailable. Observed OS threads include idle pools.
  The worker banner confirms the requested pool, not simultaneous utilization.
- Trials alternate forward/reverse order. Warmups do not enter the median or
  MAD. Incomplete, mismatched or failed sweeps exit nonzero without overall
  ratios or fits. A single round is a smoke test. See the [measurements and
  accounting limits](resource-study.md) before interpreting RSS or slopes.

## Scientific and performance decision gate

[Decision record, budgets and rollback criteria](performance-decisions.md).
[D0: GFN1/2 SCC column counts and three negative experiments](d0-scc.md)
uses `gate-d0.json` for the 33-atom adduct and 113-atom Taxol.
`tools/decision_gate.py` runs a predeclared set of positive cases, checks all
scientific observations before estimating any benefit, and accounts for paired
wall times and peak RSS. `gate-control.json` is a two-size A/A control.
A `review` verdict requests independent scientific review; it never changes
the executable, its defaults, or CI pass criteria.

## Specialized benchmarks

`test/` checks numerical results. `bench/tools/bench_landscape.py` measures
PES task latency. For g-xTB 2.0.1 see the [0.7.6 Hessian comparison](gxtb-hessian-0.7.6.md)
and `bench/tools/bench_gxtb_hessian.py` for a separate accuracy and timing sweep.

It times one fixed set of tasks on fixtures that are **in the repository**
(nothing is generated, nothing is downloaded) and prints a table of wall-clock
times.  It prints numbers, not verdicts: timings depend on the machine, the
load, the compiler and the BLAS, so **no gate runs this tool** and it has no
`--check` mode.  Compare two runs of the same machine and the same binary; never
compare a run against a stored number.  For a byte-identical rebuild of that
binary see [Reproducible builds](../README.md#reproducible-builds).

## Running it

```bash
# after a normal configure (the target exists when a Python 3 interpreter is found)
cmake --build <build-dir> --target benchmark

# or directly, which also works for an installed binary
bench/tools/bench_landscape.py <build-dir>/oxtb
bench/tools/bench_landscape.py <build-dir>/oxtb --runs 5          # more repetitions
bench/tools/bench_landscape.py <build-dir>/oxtb --only lvib,lirc-hpc
bench/tools/bench_landscape.py --list                            # the case table
```

The machine model is pinned: `OMP_NUM_THREADS=1` and `OPENBLAS_NUM_THREADS=1`
are forced into the child environment, one process per timed run, a **fresh
rundir per repetition** and `--norestart`.  `XTBPATH` is inherited, not set — the
build tree finds its own parameter directory (see `AGENTS.md` §5, exception #1).

## Cases

| case | task | fixture | atoms |
|---|---|---|---|
| `sp-gfn2` | `--sp` | `examples/sp/sp-01-gfn2-single-point-json/input.xyz` | 30 |
| `lopt-lbfgs` | `--lopt --lopt-engine lbfgs` | `examples/lopt/lopt-01-lbfgs-from-distorted/input.xyz` | 33 |
| `lopt-rfo` | `--lopt --lopt-engine rfo` | same input | 33 |
| `lvib` | `--lvib` | `examples/hess/hess-01-numerical/input.xyz` | 30 |
| `lts-band-neb` | `--lts --lts-method neb` (5 images, 5 steps) | `examples/structures/benzoic_acid_dimer/reactant.xyz` -> `ts_guess.xyz` | 30 |
| `lirc-hpc` | `--lirc --lirc-method hpc --lirc-max-steps 40` | `examples/irc/irc-01-four-methods/input.xyz` | 30 |
| `hess-taxol` | `--hess` | `assets/inputs/xyz/taxol.xyz` | 113 |

The default repetition count is 3, except for the two cases that cost of the
order of 10 s per run (`lopt-rfo`, `hess-taxol`), which default to 1; `--runs`
overrides both.  The whole default set takes about 75 s on the reference machine.

**The `evals` column** is the landscape engine's energy-evaluation counter
(`landscape engine: energy evaluations`), which is the quantity most of the
speedup candidates in `docs/_simplify-recon/220-performance-campaign.md` move.
The native `--sp` and `--hess` routes do not print it, so their rows show `-`.

**A non-zero exit status** in the table is not a defect of the tool: the band
case stops at its 5-step budget on a real reaction path (reactant -> TS guess,
5 images), so it reports "band reached the iteration limit without converging"
and exits 1 like any other bounded `--lts` run.  It is deliberately the
propagating case: a band that converges after zero iterations (a degenerate
reactant/product pair) would only time the initial interpolation and could not
see a change of the band kernel.

## Baseline at `4f1a0ef`

Release `-O2`, `gfortran 12.2.0`, one thread, idle 8-core machine, median of the
`n` runs, recorded by the campaign's step 0 (report
`docs/_simplify-recon/221-step0-benchmark-and-s2.md`).  The band row is the one
number report 221 changed: at `4f1a0ef` a failed search still paid for a
confirmation Hessian, which the five-step budget case shows as 211 evaluations
and 1.96 s; after the S2 fix (only a converged search is confirmed) the same
command line costs 31 evaluations and 0.26 s.  The endpoint cache of the next
commit (`landscape_band_endpoint_cache`, report 223) removes the two fixed
endpoints from every sweep after the first, which the same case shows as **20
evaluations and 0.19 s** (measured on the fixed tree of report 225, gfortran
12.2.0).  Every other row is unchanged.

| case | n | median / s | min / s | max / s | evals |
|---|---|---|---|---|---|
| `sp-gfn2` | 3 | 0.021 | 0.021 | 0.022 | – |
| `lopt-lbfgs` | 3 | 0.626 | 0.618 | 0.636 | 43 |
| `lopt-rfo` | 1 | 14.804 | 14.804 | 14.804 | 1015 |
| `lvib` | 3 | 1.098 | 1.094 | 1.131 | 181 |
| `lts-band-neb` | 3 | 1.963 | 1.943 | 1.995 | 211 |
| `lirc-hpc` | 3 | 2.275 | 2.271 | 2.341 | 221 |
| `hess-taxol` | 1 | 55.112 | 55.112 | 55.112 | – |
| **total (medians)** | | **75.9** | | | |
