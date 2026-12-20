# g-xTB 2.0.1 molecular references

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
