# g-xTB 2.0.1 data layer (P1)

This is **not** a runnable calculator or a new CLI option. `xtb_gxtb_parameters`
provides `get_gxtb_element(env, z, element)` for H–Lr. Check `env` before using
the result. The element owns its fixed-size shell records; there is no mutable
module state, file lookup, compiler-generated data at configure time or runtime
Rust dependency. Only `1:nshell` and `1:nprim` are active. Use the fractional
occupations as supplied; do not infer them from the GFN2 core count. `nao`
counts spherical functions. The two weight vectors are ordered `(linear,
quadratic, sqrt-CN, q*CN)`; do not multiply the quadratic entry by the H0
linear scale. Primitive coefficients are **not** normalized contractions.

## Provenance and layout

Method background: Froitzheim et al., [g-xTB](https://doi.org/10.26434/chemrxiv-2025-bjxvt).
Data and conventions adapted from [axtb](https://github.com/atomsforhumanity/axtb/tree/296b286af94bc4f2276d087e8e681caad384ec82)
(`296b286af94bc4f2276d087e8e681caad384ec82`, see its NOTICE and individual
source headers). No Grimme executable, object files, or disassembly are used by
the importer. The tables are for 2.0.1, not a selectable legacy 1.1 method.

| Fortran module suffix | axtb input | Layout |
|---|---|---|
| `v201` | `crates/gxtb/src/data/v2_0_1.rs` | All 57 arrays. E.g. `ref_occ(shell,Z)`, `onecx(pair,Z)`. |
| `basis_data` | `crates/gxtb/src/data/qvszp.rs` | First `nshell(Z)` shells. One-based `first_shell` and `first_primitive` include an end sentinel. Exponents in bohr⁻². |
| `shared` | `crates/gxtb/src/data/v1_1.rs` | Nine tables shared with 2.0.1. `gmunu` has 9 entries per Z; `k3_pair` is indexed by `Zi+103*(Zj-1)`. |
| `d4_data` | `crates/d4/src/data.rs` | Eight D4 reference tables including `alphaiw(frequency,reference,Z)` and `secaiw(frequency,system)`. |

Generated tables are immutable **source data**, not a request to use every
value directly in an equation. Preserve source units and indexing when
checking them; e.g. the packed D3 radii are supplied in Å, not bohr. Model
constants outside the table files, normalisation, screening, derived D4
weights, and model equations belong to the consuming kernels. The last Rust
index becomes the first Fortran index; flat arrays retain source ordering.
No tables are transposed in memory. Private chunks limit continuation lines.

## Reproducibility (maintainers only)

From the repository root, after a GNU CMake build in `$build`:

```sh
python3 src/gxtb/tools/generate.py ../../rust/axtb --check
python3 src/gxtb/tools/verify.py ../../rust/axtb "$build/include"
```

Omit `--check` to regenerate after reviewing the pinned inputs in
`tools/inputs.sha256`. The second check independently compiles the original
Rust tables with rustc and reads the Fortran values from the built modules and
`liboxtb.a`. It compares native binary64 words and integer indices widened to
64 bits, including the basis offsets. The two programs must agree on all 81
tables (59,810 entries). This check is optional; ordinary builds/tests do not
require a sibling checkout. Do not change the source revision or the expected
counts just to make a failing comparison pass.
