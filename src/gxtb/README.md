# g-xTB 2.0.1 molecular calculator and PES tasks (P1–P8)

`oxtb water.xyz --gxtb --grad --ljson` selects the native molecular
calculator. `--sp` is the default. `newGxTBCalculator` constructs an
independent `TCalculator` before any GFN wavefunction or restart setup.
Both tasks evaluate the Cartesian derivative; only `--grad` writes the
Turbomole and ORCA files. `$fix` projects the reported gradient before
its norm is computed. No orbital gap, strain or restart data are exposed.
The same calculator supplies `--opt`, `--ohess`, `--lopt`, `--lscan`,
`--lts`, `--lirc`, `--lvib` and native `--hess`. Except for the explicit
[serial FD seed](../../bench/d4-restart.md), electronic restarts are off.
Native optimization engines, periodic systems, solvation and
generic property requests are rejected. Reusing a geometry or band is not
an electronic restart.

## Internal electronic response (B3b-1/2)

`xtb_gxtb_fixed::fixed_kernel` differentiates the 16 fixed-geometry Fock
slots with respect to total and spin density; `apply_gxtb_kernel` accepts
one spin-summed channel or two (alpha, beta). The electrostatic, charge-
dependent two-body revD4, exchange and bond-order responses are analytic.
The geometry-only slots have zero density derivative.

`xtb_gxtb_response::solve_gxtb_response` takes a matching `fixed_geometry`,
a converged full-orbital `scf_result`, temperature in K and a single
symmetric fixed-density Fock and overlap perturbation. The reference must
match the geometry, charge, metric and temperature; the reconstructed Fock
must agree with the mixed Fock within 1e-8 Eh. Request a tight SCF explicitly
(the regression uses accuracy 1e-7). Neither the electronic state nor the
accuracy is changed by the solver.

Matrix-free conjugate gradients act on scaled MO-pair matrices, not a dense
orbital-pair Jacobian. Finite-temperature calculations project out the
chemical-potential direction separately for each spin. A successful result
contains spin-resolved density, energy-weighted density and total Fock
derivatives, iteration count and relative residual. Unstable or unconverged
solves return an environment error, not a numerical fallback. This internal
API also underlies the g-xTB `response` Hessian source. Native
`--gxtb --hess --hess-source response` and `analytic` are available, as are
suite `--l*-hessian response|analytic` settings where the selected algorithm
requests a Hessian. The nuclear perturbations in
`test/unit/gxtb_response_probe.f90` remain finite differences for validation.
Numerical Hessians remain the default.

## PES validation and limits

Numerical Hessian routes use central differences of analytic gradients (cold by default).
Native `--hess` supports `--hess-source numerical|analytic|response`; its
analytic and response g-xTB routes include dipole IR intensities. Suite
`--lvib --lvib-hessian analytic|response` can use the same g-xTB derivatives,
but suite IR/Raman intensity columns remain zero placeholders. Analytic and
response require no fixed/frozen atoms, ODLR disabled and one Hessian worker;
SCC accuracy defaults to 1e-7, with explicit task-specific `--l*-sccacc`
preceding explicit `--acc`. Compare at a stationary geometry: projection
conventions can differ away from stationarity. D2 model Hessians are not
defined beyond Rn. Cold starts do not guarantee following the same electronic root
across geometries: inspect step and SCF sensitivity before interpreting
soft modes or near-degenerate electronic states.

### Electronic-state limits in 0.6.0

An isolated-atom comparison at 0 K (neutral, minimum parity spin, accuracy
1 and 0.0001) found different energies or SCF convergence between builds
for Pm, Eu, Tb, Dy, Ho, Er, Tm, Pa, Pu, Cm, Cf, Es and Fm. Changing only
the OpenBLAS kernel also changed the outcome for each of these atoms.
Element coverage is not a guarantee of the same SCF root. Specify the spin
of the intended state; do not interpret cross-root energy differences as
chemical barriers. No temperature or spin change is made on failure.

For fully polarized alkali atoms, the reference population is slightly
below one. Spin validity uses the rounded electron count, while the Aufbau
step retains the signed fractional remainder of the minority channel, as
in axtb's `base/src/occupations.rs`. The CLI regression checks Li through
Fr against the 2.0.1 reference and rejects excess spin.

The `gxtb-pes` tests reproduce water optimization, bidirectional and grid
scans, NH3 inversion via P-RFO and CI-NEB, and a two-ended GS IRC. They
compare Cartesian Hessians, frequencies and mode directions at the water
minimum and NH3 saddle, and independently check both endpoint spectra.
See `test/unit/gxtb_pes_check.py` for the geometries and controls.

`xtb_gxtb_parameters`
provides `get_gxtb_element(env, z, element)` for H–Lr. Check `env` before using
the result. The element owns its fixed-size shell records; there is no mutable
module state, file lookup, compiler-generated data at configure time or runtime
Rust dependency. Only `1:nshell` and `1:nprim` are active. Use the fractional
occupations as supplied; do not infer them from the GFN2 core count. `nao`
counts spherical functions. The two weight vectors are ordered `(linear,
quadratic, sqrt-CN, q*CN)`; do not multiply the quadratic entry by the H0
linear scale. Primitive coefficients are **not** normalized contractions.

## Analytic gradient

[Workspace lifetime and checks](../../bench/d3-workspace.md): the optional
trailing `run_gxtb_scf` workspace is an output for one gradient, not a restart.
Only consume it after convergence. `release_fixed` moves basis and moments
and invalidates the source snapshot. `assemble_parts` consumes the scratch
of one successful `evaluate_parts` call with the same state; use
`evaluate_fixed` to retain the full decomposition instead.

`xtb_gxtb_gradient::run_gxtb_gradient(env,z,xyz,charge,opts,res,grad)` runs
one SCF using the inputs described below (cold unless `seed=` is supplied). On success `grad(3,n)` is
the Cartesian energy derivative in Eh/bohr, **not** the force. Check `env`
first: a failed calculation leaves the allocatable output unallocated.

For the 2.0.1 program convention, potentials multiplying Mulliken moment
derivatives use `res%input_density` from the final raw Fock build. Explicit
terms use the final mixed-Fock density. The Pulay term uses the occupied,
energy-weighted orbitals. Both basis responses feed the CN and EEQ-BC
adjoint; revD4 has its own coordination derivative. No displaced SCFs are
used in production. At loose convergence the program gradient can differ
from the derivative of the fully converged energy.

`o-xtb/gxtb-gradient` checks the ten official fixtures, rotation with atom
reversal, net force and torque, and a failed SCF. A separate official water
run (`--acc 100 --etemp 0`, otherwise the same settings) distinguishes the
two densities. Independent five-point energy stencils use cold SCFs at
accuracy 1e-5 and displacements of 0.002 and 0.001 bohr.

## Cold SCF

`xtb_gxtb_scf` provides `run_gxtb_scf(env,z,xyz,charge,opts,res)` for an
isolated molecule. `xyz(3,n)` is in bohr and charge in e. `scf_options()`
uses 0 K, accuracy 1, a limit of 250 iterations, damping 0.2, seven DIIS
vectors and `uhf=-1` (infer from parity). A nonnegative `uhf` specifies the
number of unpaired electrons. It is not a multiplicity. No automatic temperature
change or alternate method is used. An optional `seed=` on SCF and gradient
calls takes an immutable `gxtb_snapshot`. The caller commits a successful
accepted result explicitly. Use a separate snapshot per trajectory, image or
IRC direction. Trial calls never replace the seed; no DIIS history is copied.

The cold first Fock uses zero density and moments with EEQ-BC charges distributed
in proportion to the shell reference populations. Subsequent steps use
Mulliken charges. Iteration 1 uses the raw Fock, iterations 2 and 3 normally
use damping. Starting with iteration 3, store the entire unmixed Fock and
its difference from the preceding mixed Fock across both spins. Singular
DIIS selects the latest raw Fock and increments `res%fallbacks`. The energy
and RMS tests (`1e-6` Eh and `2e-5` Eh times accuracy) latch separately.
A converged calculation returns the last **mixed** eigensystem, with no
additional diagonalization of the Fock built from that density.

Check `env` and `res%converged` before using a result. A limit failure is
an error; the retained energy is diagnostic. `res%energy` in Eh includes
`core`, all 14 `terms` below, and `entropy_term` (−TS). Only iterations
`1:res%iterations` are defined in `energies`, `residual`, `electrons(spin,it)`
and `occupations(orbital,spin,it)`. Restricted jobs have one spin-summed
channel. `eps`, `coeff`, `density`, `mixed` and `overlap` are the final
orbital energies, MO coefficients, AO density, mixed Fock and overlap.
The cold solver currently uses the term-resolved P4 path; it is intended
for numerical validation rather than large-system performance.

**Multiple solutions:** convergence does not guarantee the lowest-energy
state. At 7 Å and 300 K, H₂ has three restricted stationary densities.
The off-diagonal AO density distinguishes solutions with nearly identical
sorted occupations. Do not compare gradients across branches; see the
[SCF fixtures](../../test/inputs/gxtb/README.md).

## Fixed-density evaluation

Use `xtb_gxtb_fixed` as the entry point. The term kernels underneath it
assume matching, already validated geometry, basis and density arrays.
`prepare_fixed(env,z,xyz,charge,state,nao,core)` takes coordinates in bohr
and total charge in e. It builds the geometry-dependent basis, AO moments,
H0, anisotropy and ACP. The returned `core` is the constant atomic increment
in Eh. Rebuild the snapshot whenever the geometry or molecular charge changes.

`evaluate_fixed(env,state,p,m,e,f)` takes real symmetric AO matrices
`p = P_alpha + P_beta` and `m = P_alpha - P_beta`. Set `m` to zero for a
restricted density. These may be trial matrices: the kernel does not enforce
idempotency or an electron count. Check `env` after each call. The outputs
are 14 separate energies and 16 symmetric AO derivative matrices, in Eh:

| Slots | Energy | Density differentiated |
|---|---|---|
| 1–4 | Isotropic electrostatics, orders 1–4 | p |
| 5–6 | Self-consistent repulsion, AES | p |
| 7 | Spin polarization | m only |
| 8–10 | H0, dipole anisotropy, ACP | p |
| 11–12 | revD4 pair and neutral ATM | p (ATM derivative zero) |
| 13–14 | Exchange including onsite, bond order | p |
| 15–16 | No extra energy | m derivatives of 13–14 |

The electronic alpha/beta matrices are `Fp ± Fm`, where `Fp` sums slots
1–6 and 8–14 of `f`, and `Fm` sums 7, 15 and 16. Count `core` once outside
`sum(e)`. The charge derivatives here are taken through Mulliken populations,
not through the geometry-only EEQ-BC charges. No entropy, occupations or SCF
convergence are implied. In particular the term-resolved matrices require
16 dense AO blocks and the present evaluator recomputes the neutral ATM
term each call. This validation interface is not a production SCF loop.

## Geometry and charge response

`prepare_gxtb_geometry(env,z,xyz,charge,g)` takes atomic numbers, a `(3,n)`
array in bohr and total charge in e. Check `env` before using the result.
Pass `g%q` and `g%basis_cn` to `build_gxtb_basis`. `g%cn` is the main model
CN; `g%bc_cn` and `g%qloc` enter EEQ-BC only. All three counts have an
inclusive 25 bohr cutoff. The bond capacitance and Coulomb coupling do not.
`g%core` is the constant sum of atomic increments in Eh, not a total energy.
`g%scale(:,1:4)` holds the repulsion exponent and the IPEA, Hubbard and AES
dipole multipliers; `g%dscale` differentiates them with respect to `g%cn`.

`geometry_gradient(env,g,wq,wc,wb,grad)` evaluates the reverse derivative of
`dot(wq,q)+dot(wc,cn)+dot(wb,basis_cn)` using the stored LU factors, with
weights held fixed. It replaces `grad` (Eh/bohr). Add the scale contributions
to `wc` before the call. Use the original prepared state without modifying
its arrays; rebuild it for each geometry. A failed or ill-conditioned solve
(1-norm condition number above 1e12) is an error, never a fallback charge.
The condition check currently solves for all columns of the inverse; this
costs another dense matrix and cubic work during preparation. Neither the
inverse nor a full Cartesian charge Jacobian is retained.

## Basis and moment interfaces

`build_gxtb_basis(env, at, q, cn, basis)` consumes **EEQ-BC charges** and the
**basis CN**, both supplied by the caller. Neither the SCF charges nor the
revD4 CN can replace them. Rebuild when geometry or these inputs change.
`basis%scf` and `basis%h0` share a one-based AO layout: `first_shell(atom)`
and `first_ao(shell)` have end sentinels, `shell_atom` and `ao_shell` map back.
Both bases use the SCF minimum exponent for the molecular distance cutoff
`min(40,sqrt(50/min_alpha))` in bohr. H0 has different exponents and charge
weights. `q_scf` and `q_h0` carry `value`, `dq`, `dcn`. The regularized CN
term is `sqrt(CN+1e-12)-1e-6`.

For each contraction, `coeff` includes the normalization of the Cartesian
x^l primitive and of the contracted function. `dc` is its derivative with
respect to the **effective** charge. `gxtb_shell_pair(env,ci,cj,vec,block,dr,dqi,dqj)`
uses `vec=Ri-Rj` (bohr), the first center as moment origin, and spherical
components ordered by m from −l to +l (p: y,z,x). `block(component,i,j)`
is zero padded to (10,7,7): S, Dx,Dy,Dz and traceless Qxx,Qxy,Qyy,Qxz,Qyz,Qzz.
`dr(:,:,:,k)` includes the moving origin and holds the charges fixed; the
other center has the opposite derivative. `dqi` and `dqj` are separate
partials, including both contributions when the centers coincide. To obtain
a geometry derivative add the effective-charge response via `dq` and `dcn`
for each center. These routines do not solve the charge equations.

`build_gxtb_moments(env,basis,xyz,moments,s_h0)` takes `(3,nat)` coordinates
in bohr. `moments%s`, `%dipole` and `%quadrupole` have the AO indices first,
then the component where applicable. Both directions of S are averaged;
dipole and quadrupole blocks are **not** symmetric because their origins
change. Optional `s_h0` is the symmetric H0-basis overlap **before** any
Hamiltonian scaling. The pair routine screens individual primitives at
exponent 25; callers iterating over pairs must also apply `basis%cutoff`.
No dense molecular derivative tensors are allocated. Check `env` before
using outputs. See `test/inputs/gxtb/README.md` for the matrix oracle.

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

## Nuclear perturbations and response Hessian (internal Fortran API)

`xtb_gxtb_tangent::fixed_tangent` differentiates S and the 16 Fock slots
along a Cartesian direction at **fixed AO density** (total and spin). This
includes the implicit EEQ-BC solution, both contracted bases and the moving
multipole origins. It does not include the density kernel a second time.
Derivatives assume a smooth branch away from screening cutoffs.

`xtb_gxtb_response_hessian::run_gxtb_response_hessian(env,ref,step,result)`
requires a stationary, full-orbital SCF result. For each Cartesian coordinate
it solves CPKS, then evaluates the gradient and dipole at `R ± step` with
`P ± step*dP` and positive `W ± step*dW`. There are no displaced SCFs.
The final central difference has second-order step error: **this is not a
fully analytic Hessian**. It does not change the CLI numerical Hessian.
`result%hessian` is raw (Eh/bohr²), unsymmetrized and unprojected, with
columns x1,y1,z1,...; `dipole_derivatives(3,3*N)` is in e. Check the
environment and `result%converged` before using either array.

The tangent probe checks all slots against fourth-order differences. The
response Hessian probe extrapolates two steps against cold SCFs and an
independent AO dipole sum. For thermal derivatives it explicitly sets
`scf_options%occupation_tol=1.e-13_wp` electrons per channel before spin
scaling: finite differences amplify residual particle-number error. Only
tightening is supported; the program default remains `sqrt(epsilon(1._wp))`.

## Explicit curvature and electronic cross term (B3b-5)

`xtb_gxtb_explicit::explicit_mixed` evaluates the bilinear derivative of
`E(R,P) - Tr(W S(R))` at fixed AO densities. Supply two Cartesian directions,
spin-resolved P and positive W. For unit coordinate directions the eight
outputs are in Eh/bohr²: electrostatics (including spin and repulsion),
dipole anisotropy, H0, ACP, exchange, bond order, revD4 including ATM, and
Pulay. `response_cross` contracts the 16 Fock perturbations and overlap
from direction x with the spin-resolved `dP,dW` from direction y. It adds
`Tr(F^x dP^y) - Tr(S^x dW^y)`, not a second copy of the geometry response.
Neither routine solves an SCF or assembles the full molecular Hessian.

The CN, implicit EEQ-BC, anisotropy and exchange derivatives are analytic.
The electrostatic potential contraction includes the moment kernel once and
both geometry–moment cross terms. Four local derivatives still use a
fourth-order centered stencil at offsets −2, −1, 1, 2 times
`h = 2e-4 / max(1, maxval(abs(direction)))`:

- `moments_mixed`: SCF shell moments along y, varying centers, EEQ charge
  and basis CN, including the change of the x tangent.
- `h0_mixed`: H0 and projector tangents along y, also varying main CN.
- `fixed_moment_mixed`: explicit pair forces and scale derivatives along y
  with Mulliken variables fixed.
- `dispersion_mixed`: dispersion gradient along x at fixed atomic charges.

The two AO stencils keep the atom-pair and primitive screening decisions
of the central geometry. Exponents are fixed, so rescaling the primitive
threshold by the ratio of displaced to central squared distance keeps the
same contraction branch without changing the displaced integrals. This is
a derivative of the selected branch, not a derivative of a discontinuity.
The other local stencils still require smooth neighborhoods. Cold-SCF
finite differences can cross screening boundaries; check more than one step.
These stencils do not difference the complete molecular gradient. The directional API
prioritizes verification over speed; do not infer full-Hessian scaling from it.
`gxtb-explicit` tests individual terms against extrapolated energy differences,
the sum against gradient differences, and the electronic cross term against
an independent density perturbation.

## Analytic Hessian assembly (B3b-6, internal Fortran API)

`xtb_gxtb_analytic_hessian::run_gxtb_analytic_hessian(env,ref,result,tol,max_iter)`
takes a converged, stationary full-orbital `scf_result`. The last two controls
are optional (relative CPKS tolerance `1e-11`, iteration limit `500`). It
neither runs displaced SCFs nor differences the molecular gradient. The
analytic method name follows axtb: the four local stencils listed above
remain, so this is not a purely closed-form second derivative.

On success, `analytic_hessian_result%hessian` is the **unsymmetrized** sum of
`explicit_part` and `response_part` in Eh/bohr². `asymmetry` is the largest
absolute difference between transposed entries. The output also carries the
CPKS `iterations` and `residual` for each Cartesian column, and
`dipole_derivatives(3,3*N)` in e. The latter differentiates the Mulliken
charges, positions and local dipoles including the density response. There
is no mass weighting, projection, intensity calculation or CLI dispatch.
Errors leave `converged` false and the result arrays unallocated.

The implementation solves one column per Cartesian coordinate and retains
three electronic responses at a time. It evaluates every ordered pair of
coordinates. The electronic contraction shares each row tangent across three
columns. In a separate column traversal, the explicit part reuses shell-pair
integral derivatives at the four local stencil nodes for all row directions.
This improves the analytic path, not the default numerical Hessian.

`explicit_mixed` accepts a caller-owned optional `explicit_workspace`.
Without it the routine recomputes each shell pair. With it, exact keys cover
atomic numbers, central coordinates, EEQ charges and basis CN, and their
column-direction perturbations. Screening uses the central geometry. The
row-direction and mixed charge/CN factors, density contractions, ACP and
electronic response are **not** memoized. No symmetry substitution is made.
One column owns at most 16 MiB of moment and 8 MiB of H0 cache payload;
if a cache would exceed its budget or allocation fails, that group computes
the same integrals directly. These caps exclude descriptors and non-cache
storage. The local four-point formulas and their steps are unchanged.

The `gxtb-explicit` probe compares all eight contributions with and without
reuse, including changes of direction, geometry and density. The `gxtb-analytic_hessian` probe
checks every column against extrapolated, independently reconverged cold
SCFs, including thermal and open-shell cases, and tests translation,
asymmetry, failed solves and stale references.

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
