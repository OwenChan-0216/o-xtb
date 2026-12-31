# Benchmark input geometries

All coordinates in `bench/inputs/*.xyz` are in Angstrom (the standard XYZ convention).
The charge and spin stated here are supplied by the corresponding manifest case's CLI
arguments where needed; XYZ itself does not encode them.

- `water-12.xyz` and `water-24.xyz`: frozen outputs of
  `bench_scaling.water_cluster(4)` and `(8)`, neutral singlets on the same
  4 Å grid. These are fixed geometries for g-xTB gradients, not minima.
- `water.xyz`: hand-authored three-atom H2O geometry, neutral singlet, O at the
  origin and H atoms at (0, ±0.757, 0.586) Å. It is a compact smoke-test geometry,
  not a claimed equilibrium structure. Used for the five-method SP set and other
  small task checks. The extended GFN-FF cases translate identical waters by
  4 Å along each axis on 4³ and 6³ grids (192 and 648 atoms). These isolated
  clusters are size probes, not liquid-water ensembles or periodic cells.
- `methanol.xyz`: neutral singlet, copied from the CH3OH fixture in
  `bench/tools/bench_gxtb_hessian.py`. This deliberately nonstationary geometry
  exercises a primitive-screening boundary in the analytic Hessian tests.
- `oxygen.xyz`: hand-authored O2, 1.210 Å bond. The neutral triplet uses two
  unpaired electrons (`--uhf 2`); the charged case uses charge +1 and one unpaired
  electron (`--chrg 1 --uhf 1`). Both exercise open-shell gradient calculations.
- `ammonia-prfo.xyz`, `ammonia-reactant.xyz`, and `ammonia-product.xyz`: hand-built
  four-atom NH3 inversion geometries with N at z = +0.03, +0.38, and -0.38 Å,
  respectively. All are neutral singlets. The geometry family mirrors the small
  deterministic PES fixtures in `test/unit/gxtb_pes_check.py` and is used for
  PRFO and CI-NEB cases.
- `ammonia-ts.xyz`: the IRC start, taken from the 0.7.6 acceptance run
  (`--gxtb --lts --method prfo --lts-level tight --lts-hessian analytic`
  on the +0.03 Å geometry). The input is fixed, not produced during timing.

Other benchmark inputs intentionally reuse repository geometries rather than
maintaining duplicate copies: Taxol at `assets/inputs/xyz/taxol.xyz`; periodic quartz
at `assets/inputs/coord/quartz.3d.coord` (native GFN0 and GFN-FF SP, with
native periodic GFN2 as a rejection control); and the neutral 33-atom adduct
at `examples/structures/anthracene_maleic_anhydride/product.xyz`. Paths in
the manifests are repository-relative. All remaining cases are neutral with
zero unpaired electrons.
