# g-xTB 2.0.1 molecular references

## P4 fixed-density oracle

`fixed.rs` is a maintenance-only example for axtb 296b286. The default
output `fixed.dat` covers three non-collinear cases: water, H/O/Ce and
C/F/Fe. `fixed-all.dat` covers each element paired with H, then Ce/Fe and
Ne/F. Both files are mandatory for `o-xtb/gxtb-fixed`; no Rust executable
is needed by CTest. The densities are synthetic trial matrices, not SCF
solutions. Neither an energy nor a gradient here is an official total.

Each case starts with atom count, charge, AO count and open-spin flag,
followed by Z and xyz (bohr) per atom, then 14 energies (Eh) in the order
specified in `src/gxtb/README.md`. Lower-triangle records are ordered by
row then column and contain total and spin densities plus 16 Fock entries.
The end marker is four zeros. The oracle differentiates reference **energies**
with a five-point stencil on each diagonal and symmetric off-diagonal AO
pair. For bond order it subtracts exchange without the `K/2` kernel from
full exchange. CTest also perturbs the Fortran alpha and beta densities
separately at two step sizes and checks each trace, not just their sum.

To regenerate, use the temporary checkout recipe in P2 below, replacing
`moments` by `fixed` and adding `--release` to `cargo run`. Repeat with
`--example fixed -- --all-z` and redirect that output to `fixed-all.dat`.
Use the same locked dependencies and floating-point environment for byte
comparison. The numerical tests allow 1e-9 Eh per energy and 1e-8 Eh per
matrix entry and directional derivative.

## P3 geometry and charge response

`geometry.dat` comes from `geometry.rs` at the same axtb revision as P2.
Use the recipe below with `geometry` replacing `moments`. Each case starts
with atom count, charge and core increment (Eh); zero atoms ends the file.
Each row gives Z, xyz (bohr), main/basis/EEQ-BC CN, local and solved charges,
repulsion alpha, IPEA/Hubbard/AES dipole multipliers, and the Cartesian
derivative of the sum of charge, main CN and basis CN weighted by one-based
atom index. The 109 cases cover all 103 elements, an isolated ion, charged
fragments and the 25 bohr boundary. `o-xtb/gxtb-geometry` also differentiates
a separate overlap-plus-scales probe via two five-point stencils.

## P2 ordered AO matrices

`moments.dat` is the stdout of `moments.rs`, a **test-only** exporter using
`axtb` and `axtb-gxtb` at `296b286`. It is a synthetic H/O/Ce arrangement,
not an SCF benchmark. The first record is atom count, AO count and molecular
pair cutoff (bohr). The next three rows give Z, Cartesian coordinates (bohr),
supplied test charge, basis CN, SCF effective charge and H0 effective charge.
P2 passes those CN values as inputs. P3 can check their construction.

The remaining 441 records cover **every ordered AO pair** with the second
index varying fastest. Each contains S, H0-basis S, Dx, Dy, Dz, Qxx, Qxy, Qyy,
Qxz, Qyz and Qzz in atomic units, about the atom of the first AO. The Rust
exporter calls the independent reference assembly; no production o-xtb
routines are used to generate the fixture. CMake stages the data only, and
`o-xtb/gxtb-matrices` checks the 4,851 values to 1e-10 absolute error.

To reproduce offline with an already cached reference checkout (Bash, from
this repository root; the temporary example never modifies the checkout):

```bash
(
  set -eu
  temp=$(mktemp -d); trap 'rm -rf "$temp"' EXIT
  ax=../../rust/axtb
  cp -r "$ax"/{Cargo.toml,Cargo.lock,crates,third_party,README.md} "$temp/"
  mkdir -p "$temp/crates/gxtb/examples"
  cp test/inputs/gxtb/moments.rs "$temp/crates/gxtb/examples/moments.rs"
  cargo run --manifest-path "$temp/Cargo.toml" --locked --offline --quiet \
    -p axtb-gxtb --example moments > "$temp/moments.dat"
  diff -u test/inputs/gxtb/moments.dat "$temp/moments.dat"
)
```

## Future calculator references

`reference.json` holds raw total energies (Eh) and Cartesian gradients
(Eh/bohr, **not forces**) in the given XYZ order (Å). These are future
calculator targets, **not** results calculated by the P1 parameter module.
Do not use the fixtures as proof of SCF or PES support.

Recorded from the official 2.0.1 `bin/xtb` (host 6.7.1, `26dd68d`, SHA256
`1b4e30b68ed4e88b4075f60d97f4756ee440fe92d3294cc20826d53f8121cd26`)
using the TOTAL ENERGY line and the `gradient` file. Each sample is a fresh
single-threaded `--gxtb --grad --acc 0.01 --norestart` process with explicit
charge and UHF count and default electronic temperature. The first seven
geometries are local probes. CeCl3, FrH and LrCl3 use the geometry and spin
from axtb `296b286`, `crates/gxtb/tests/reference_v2/elements/`.

For maintainers with those executables installed, run from the repository root:

```sh
python3 test/inputs/gxtb/compare.py --official /path/to/g-xtb/bin/xtb
python3 test/inputs/gxtb/compare.py --axtb /path/to/axtb
```

The comparison uses `--method gxtb-v2.0.1 --conventions gxtb` for axtb.
Limits are 1e-8 Eh for energy and 1e-7 Eh/bohr per gradient component.
No reference executable or sibling checkout is required by the ordinary
`gxtb-parameters` or `gxtb-tables` CTests. Keep nonconvergence and electronic
state branching separate from these smooth reference points: e.g. the axtb
TmH3 fixture with UHF 2 at accuracy 0.01 reaches the iteration limit, and
7 Å H2 at 300 K can produce different occupations in the two programs.
