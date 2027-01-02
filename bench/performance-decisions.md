# C-E: performance decisions

**Keep the reference implementations.** C measured existing paths, not candidate
patches. There is no scientific or performance approval to change an algorithm,
default Hessian source, restart policy or thread count. This ranking proposes
experiments, not a release schedule.

## What to measure next

The following are proposed *prospective* targets. Register a new plan before
running a candidate. Each percentage is a minimum **end-to-end time reduction**
for each designated target, followed by the maximum increase in median peak RSS.
Use a fixed build recipe and CPU mask per comparison. Run additional scientific
controls even if they are not performance targets.

| Priority | Experiment and evidence | Target and budget | Failure to watch for |
|---|---|---|---|
| 1 · D7 | Reuse central geometry and first derivatives, then batch explicit curvature. [Five small molecules](gxtb-profile-0.7.7.md): H0/ACP and moment work dominated, CPKS was below 1% of inclusive time. | Complex: 10% / 5%. Same analytic source on water and methanol. [D7 study](d7-analytic.md) adds the methanol target. | Changed screening branches or hidden raw asymmetry. Keep local stencils and compare individual contributions. |
| 2 · D0 | Separate GFN1/2 subspace solve from occupied and virtual back-transforms. [Taxol](gfn-profile.md): solve groups 38.6% / 36.8% of total, not pure LAPACK. | Complex: 10% / 5%. GFN2 adduct and Taxol SP, then GFN1 Taxol and a matched smaller input. | Lost orbitals, occupation drift, changed SCC root, missing properties. Core directory changes need separate approval. |
| 3 · D1 | GFN0 H0 gradient and integral work, not SCC mixing. [Taxol](gfn-profile.md): 36.0% and 21.3%. | Complex: 10% / 5%. Taxol and a second molecular size, with quartz as a periodic control. | Lost lattice/image terms or changed charge response. |
| 4 · D2 | [GFN-FF](gfn-profile.md) topology and neighbor generation was 57.9% on cold Taxol. Measure repeated evaluations separately. | Complex: 10% / 5%. Taxol and 192/648-atom water grids. | Changed neighbor membership, topology, periodic interactions or stale lists. |
| 5 · D3 | [Workspace study](d3-workspace.md): two trials passed for both sizes. [Water series](resource-study.md) alone did not establish an allocation bottleneck. | Low risk only for a lifetime-only change: 5% / 3%. 12- and 24-atom g-xTB gradients; additionally require 10% for combined reuse. | Aliased buffers, changed decomposition or an energy-only shortcut dropping gradients. |

[D4 projected seeds](d4-restart.md) passed snapshot, A→B→A and reverse-order
checks. Retain cold SCF by default: serial numerical vibration `pin` is an
explicit experiment, not a demonstrated speedup. [D5](d5-scf.md) retains
SYGV and Fock DIIS: none of seven challengers met both the science and
end-to-end performance criteria on both sizes. D6 shared kernels need two
backends with demonstrably identical contracts. Do not combine parent and child
inclusive phase percentages. The [worker study](resource-study.md) concerns
existing numerical Hessians, not D7. Its sampled tree RSS counts shared pages
multiple times; use a separate memory study for multiprocess candidates.

## Prospective screen

Use `gate-control.json` as an **A/A control**, not as a plan for unrelated
changes. Copy and edit it for a real experiment. Register the plan and its hash
outside the run before collecting results. No timestamp or digest alone proves
prior registration. Use Linux with `/proc` and pidfd support, Python 3.10+:

```bash
b=/tmp/ox-gx-p1/oxtb  # substitute a Release executable
python3 bench/tools/decision_gate.py --plan bench/gate-control.json \
    --baseline "$b" --candidate "$b" --output bench/results/gate-aa
```

The driver snapshots the plan, loaded cases, input hashes and binary identities.
It uses the ordinary C-A cold CLI runner and C-D process monitor. One or more
warmups, at least five measured pairs; AB/BA alternate. No rejects in the timed
set. Run `benchmark.py --suite extended` separately for expected refusals.
The small Python monitor starts **outside** the timed interval. `wait4` peaks
at or below the launcher's observed RSS floor are inconclusive, as are missing
memory or observed multiple processes. This is a single-process screen only;
sampling cannot prove absence of short-lived children.

Inspect `samples.jsonl` and `decision.json`:

- **blocked**: a failed, missing, unmatched or scientifically inconsistent run
  anywhere, including warmup. No target receives a performance verdict.
- **incomplete**: insufficient usable evidence. Like blocked, exits nonzero.
- **retain**: identical binaries or any target fails the performance criteria.
  The time statistic is the median of paired `100 × (baseline − candidate) /
  baseline`, not a ratio of unpaired medians. Report MAD and a deterministic
  10,000-resample paired median interval. A nonpositive lower bound, missing the
  registered goal, or exceeding the memory budget precludes promotion. Below
  3% is noise; below 10% requires low risk and every pair faster. Complex
  changes require at least 10%. Both the median paired percentage increase
  in peak RSS and the percentage shift between the two peak RSS medians must
  stay within budget. Inspect outliers and absolute capacity separately.
- **review**: all targets qualify for human review, never automatic approval.
  Retain and review exit zero; this is not a CI timing threshold. Repeat on
  independently scheduled runs. Do not cherry-pick targets or discard failures.

## Mandatory independent science review

The screen checks invocation, state metadata, work counts, C-A numeric
observations and file fingerprints. It **cannot establish electronic root,
raw curvature or equivalence of degenerate modes** from CLI output alone.
Before accepting a change, archive the following applicable evidence for both
builds. Missing evidence means keep the reference. Existing stricter tests win.

- Same inputs, method, charge, spin, occupations/root, temperature, accuracy,
  displacement step, projection, frozen set and completion criteria. Compare
  stable energies within 1e-8 Eh and every gradient component within 1e-7
  Eh/bohr. Check the probe/CLI comparisons in `tools/test_gfn_profile.py` and
  the g-xTB SCF and gradient tests. Separate root changes and nonconvergence.
- For analytic curvature, use `test/unit/gxtb_analytic_hessian_probe.f90`:
  unprojected, unsymmetrized H within 1e-8 Eh/bohr², raw max asymmetry at
  most 1e-9 Eh/bohr². Do not substitute the printed Hessian. Compare common
  projected stable frequencies within 1 cm⁻¹ and sign-invariant mode overlap;
  for degeneracies compare subspaces rather than individual eigenvectors.
- Use `test/unit/gxtb_hessian_acceptance.py` and `test/unit/gxtb_pes_check.py`
  for the imaginary direction, one saddle, both IRC wells, fixed atoms,
  restart isolation and displaced failures. Inspect [known limitations and
  source-specific accuracy](gxtb-hessian-0.7.6.md) before comparing methods.
- Roll back on scientific drift, reduced task completion, irreproducible gains
  or memory regression. Do not recover a pass by changing temperature, root,
  tolerances, baseline inputs or the registered budget.
