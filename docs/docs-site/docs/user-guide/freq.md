# Frequencies and thermochemistry

Two run types do harmonic analysis:

* `--hess` - the native Hessian of the input geometry;
* `--lvib` - the suite's frequency task: harmonic frequencies, normal modes
  and a thermodynamic table.

`--ohess` first minimises the geometry and then runs frequency analysis. Its
native or suite route depends on the selected optimizer; suite vibration
outputs retain zero IR/Raman intensity placeholders, unlike native g-xTB
`--hess` analytic/response IR.

```bash
oxtb water.xyz --gfn 2 --lvib
```

## How the Hessian is built

The default Hessian source remains **numerical**: central differences of the
electronic gradient, with a finite-difference step of 0.005 bohr and an SCC
accuracy of 0.3 for displaced points. For g-xTB 2.0.1, two additional
sources solve the electronic response at one stationary SCF reference per
Hessian. Neither performs displaced SCF calculations.

* `analytic` combines explicit second derivatives with the electronic
  response. Some local terms use four-point stencils; the method is not
  entirely closed-form.
* `response` differences the gradient functional using the first-order
  density response. Use `--lvib-hess-step` to check step sensitivity.

```bash
oxtb water.xyz --gxtb --hess --hess-source analytic
oxtb water.xyz --gxtb --ohess tight --hess-source analytic
oxtb water.xyz --gxtb --lvib --lvib-hessian response --lvib-hess-step 0.002
```

Run each command in a separate directory. Only the first route computes IR
intensities from dipole derivatives. `--ohess` selects the source for the
frequency stage, not the optimizer. Both new sources require no fixed or
frozen atoms, ODLR disabled and one Hessian worker. Neither supplies Raman.
Reference accuracy defaults to `1e-7`; explicit `--acc` overrides it. If the
SCF is not stationary enough, the run fails rather than switching methods.

The suite's `--lvib-hessian` accepts `numerical` (default), `model` (Lindh-D2),
`file`, `analytic` or `response`. The analytic and response choices require
g-xTB 2.0.1, no fixed/frozen atoms, ODLR disabled and one Hessian worker.
Their IR/Raman intensity columns remain zero placeholders, not calculated
intensities. Their SCC accuracy is `1e-7` by default; explicit
`--lvib-sccacc` takes precedence over explicit `--acc`, which takes precedence
over that default. `--lvib-hess-step` and `--lvib-sccacc` tune the numerical
provider. Trailing translations and rotations are projected out unless
`--lvib-no-project` is given.

`g98.out` and `vibspectrum` use the same names and formats as the native
`--hess` output, so downstream tools that read the native files keep working.

## Thermochemistry

The thermodynamic table temperature is `--lvib-temp` (default 298.15 K).  The
quasi-RRHO rotor cutoff is `--lvib-rotor-cutoff` (default 50.0 cm^-1), the
imaginary-mode cutoff is `--lvib-imag-cutoff` (default -20.0 cm^-1, and the
minus sign is required) and the frequency scaling factor is `--lvib-freq-scal`
(default 1.0).

An xcontrol `$thermo` block (`temp`, `sthr`, `imagthr`, `scale`) is honoured
**unless** the matching command-line option is given: the precedence is
explicit command line > `$thermo` block > built-in default.

## Output

| File | Content |
|---|---|
| `hessian` | the Hessian in the native layout |
| `vibspectrum` | the harmonic spectrum |
| `vib_normal_modes` | the normal-mode displacements |
| `g98.out` | the Gaussian-style output (frequencies, thermochemistry) |
| `compliance.dat` | compliance constants, relaxed force constants and bond local-mode frequencies (multi-atom runs without frozen atoms or periodicity) |

For the non-stationary water example the three real modes are
1565.10, 3629.74 and 3642.97 cm^-1.

!!! note "To be written"
    Guidance on imaginary modes and on non-minimum structures is not written
    yet.
