#!/usr/bin/env python3
"""Scientific CLI regression for the numerical Hessian service (stdlib only)."""
from __future__ import annotations

import json
import math
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path


def fail(message: str) -> None:
    raise SystemExit(f"FAIL: {message}")


def run(exe: Path, xyz: Path, directory: Path, args: list[str], *, success: bool) -> str:
    shutil.rmtree(directory, ignore_errors=True)
    directory.mkdir(parents=True)
    proc = subprocess.run([str(exe), str(xyz), *args], cwd=directory,
                          env={**os.environ, "OMP_NUM_THREADS": "1"},
                          text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if (proc.returncode == 0) != success:
        fail(f"{' '.join(args)} returned {proc.returncode}, expected "
             f"{'success' if success else 'failure'}\n{proc.stdout[-4000:]}")
    return proc.stdout


def numeric_file(path: Path) -> list[float]:
    text = path.read_text()
    return [float(x.replace("D", "E")) for x in re.findall(
        r"(?<![A-Za-z])[+-]?(?:\d+\.?\d*|\.\d+)(?:[EeDd][+-]?\d+)?", text)]


def spectrum(path: Path) -> list[float]:
    out = []
    for line in path.read_text().splitlines():
        fields = line.split()
        if len(fields) >= 3 and fields[0].isdigit():
            try:
                out.append(float(fields[1]))
            except ValueError:
                try:
                    out.append(float(fields[2]))
                except ValueError:
                    pass
    return out


def modes(path: Path) -> dict[int, list[float]]:
    # TURBOMOLE layout stores coordinate rows, split into chunks of five mode
    # columns. Reassemble the matrix and return its actual mode columns.
    rows: dict[int, list[float]] = {}
    for line in path.read_text().splitlines():
        fields = line.split()
        if len(fields) >= 3 and fields[0].isdigit() and fields[1].isdigit():
            coordinate, chunk = int(fields[0]), int(fields[1])
            values = [float(v) for v in fields[2:]]
            row = rows.setdefault(coordinate, [])
            start = (chunk - 1) * 5
            if len(row) < start:
                row.extend([0.0] * (start - len(row)))
            row.extend(values)
    if set(rows) != set(range(1, 10)) or any(len(row) != 9 for row in rows.values()):
        fail(f'{path}: expected nine complete mode columns for water')
    ncoord = nmode = 9
    return {mode + 1: [rows[coord][mode] for coord in range(1, ncoord + 1)]
            for mode in range(nmode)}


def orthonormal_basis(vectors: list[list[float]]) -> list[list[float]]:
    basis: list[list[float]] = []
    for vector in vectors:
        residual = vector[:]
        for unit in basis:
            coefficient = sum(x*y for x, y in zip(residual, unit))
            residual = [x - coefficient*y for x, y in zip(residual, unit)]
        norm = math.sqrt(sum(x*x for x in residual))
        if norm < 1e-10:
            continue
        basis.append([x / norm for x in residual])
    return basis


def same_vibrational_subspace(a: dict[int, list[float]], b: dict[int, list[float]]) -> bool:
    # Compare the actual three vibrational columns. Gram-Schmidt removes small
    # non-orthogonality from text rounding; projection residual is invariant to
    # signs and rotations within a degenerate subspace.
    keys = sorted(a)[-3:]
    if keys != sorted(b)[-3:] or len(keys) != 3:
        return False
    av, bv = [a[k] for k in keys], [b[k] for k in keys]
    if any(len(x) != len(av[0]) for x in av + bv):
        return False
    qa, qb = orthonormal_basis(av), orthonormal_basis(bv)
    if len(qa) != 3 or len(qb) != 3:
        return False
    residuals = []
    for source, target in ((qb, qa), (qa, qb)):
        for vector in source:
            projected = [sum(sum(x*y for x, y in zip(vector, unit))*unit[i]
                             for unit in target) for i in range(len(vector))]
            residuals.append(math.sqrt(sum((x-y)**2 for x, y in zip(vector, projected))))
    return max(residuals, default=math.inf) < 2e-6


def main() -> None:
    if len(sys.argv) != 4:
        fail("usage: landscape_hessian_service_check.py EXE INPUT RUNDIR")
    exe, xyz, root = map(Path, sys.argv[1:])
    exe, xyz, root = exe.resolve(), xyz.resolve(), root.resolve()
    root.mkdir(parents=True, exist_ok=True)
    # Exercise the subspace guard with an intentionally damaged fourth-axis
    # component; the residual check must reject a changed vibrational span.
    basis = {1: [1.0, 0.0, 0.0, 0.0], 2: [0.0, 1.0, 0.0, 0.0],
             3: [0.0, 0.0, 1.0, 0.0]}
    damaged = {**basis, 3: [0.0, 0.0, 0.99995, 0.01]}
    if not same_vibrational_subspace(basis, basis) or same_vibrational_subspace(basis, damaged):
        fail("vibrational subspace residual check did not detect a damaged mode direction")

    # Both CLI hessian files are projected output matrices. Use identical
    # geometry, finite-difference step, and SCC accuracy; --acc is explicit on
    # native --hess, while --lvib also receives its displaced-point acc.
    # Tighten both SCFs so restart history does not dominate this comparison.
    hessdir, vibdir = root / "native-hess", root / "numerical-vib"
    run(exe, xyz, hessdir, ["--gfn", "2", "--hess", "--norestart", "--acc", "0.01"], success=True)
    run(exe, xyz, vibdir, ["--gfn", "2", "--lvib", "--norestart", "--acc", "0.01",
                           "--lvib-hess-step", "0.005", "--lvib-sccacc", "0.01"], success=True)
    hessian_a, hessian_b = numeric_file(hessdir / "hessian"), numeric_file(vibdir / "hessian")
    if len(hessian_a) != 81 or len(hessian_b) != 81:
        fail(f"projected Hessian files are not 9x9 ({len(hessian_a)} and {len(hessian_b)} values)")
    max_delta = max(abs(a-b) for a, b in zip(hessian_a, hessian_b))
    if max_delta > 2.0e-9:
        fail(f"same-geometry projected Hessians differ by {max_delta:.3g} Eh/bohr^2")

    # Nonstationary, looser SCC. Both nonlinear routes use mass-weighted
    # projection; a discrepancy between these files need not be a projection
    # difference. Compare the actual error, never require a minimum error.
    nonstat = root / "nonstationary.xyz"
    nonstat.write_text("3\ndistorted water\nO 0 0 0\nH 1.22 0 0\nH -0.38 1.13 0.1\n")
    nd_hess, nd_vib = root / "nonstationary-hess", root / "nonstationary-vib"
    run(exe, nonstat, nd_hess, ["--gfn", "2", "--hess", "--norestart", "--acc", "0.2"], success=True)
    run(exe, nonstat, nd_vib, ["--gfn", "2", "--lvib", "--norestart", "--acc", "0.2",
                               "--lvib-hess-step", "0.005", "--lvib-sccacc", "0.2"], success=True)
    nd_a, nd_b = numeric_file(nd_hess / "hessian"), numeric_file(nd_vib / "hessian")
    if len(nd_a) != 81 or len(nd_b) != 81:
        fail("non-stationary projected Hessian is not 9x9")
    projection_delta = max(abs(a-b) for a, b in zip(nd_a, nd_b))
    native_freq, suite_freq = spectrum(nd_hess / "vibspectrum"), spectrum(nd_vib / "vibspectrum")
    if len(native_freq) != 9 or len(suite_freq) != 9:
        fail("non-stationary projected spectra do not contain nine modes")
    frequency_delta = max(abs(a-b) for a, b in zip(native_freq, suite_freq))
    if projection_delta > 2e-6 or frequency_delta > 0.02:
        fail(f"non-stationary discrepancy: {projection_delta} Eh/bohr^2, {frequency_delta} cm^-1")

    # Feed the independently produced native matrix through the suite's file
    # provider. Both sets of modes then use exactly the same projection code.
    filed = root / "file-source"
    shutil.copy2(hessdir / "hessian", root / "source.hessian")
    run(exe, xyz, filed, ["--gfn", "2", "--lvib", "--norestart",
                          "--lvib-hessian", "file", "--lvib-hessian-file",
                          str(root / "source.hessian")], success=True)
    f0, f1 = spectrum(vibdir / "vibspectrum"), spectrum(filed / "vibspectrum")
    if len(f0) != 9 or len(f1) != 9 or max(abs(a-b) for a, b in zip(f0, f1)) > 1e-7:
        fail("numerical and file Hessian sources yield different projected frequencies")
    if not same_vibrational_subspace(modes(vibdir / "vib_normal_modes"),
                                     modes(filed / "vib_normal_modes")):
        fail("numerical and file Hessian sources yield different vibrational column subspaces")

    # Exact tetrahedral symmetry has no preferred principal axes. A singular
    # rotational basis used to trap in checked builds, even without a mask.
    methane = root / 'methane.xyz'
    methane.write_text('5\nspherical top\nC 0 0 0\nH .629 .629 .629\nH -.629 -.629 .629\n'
                       'H -.629 .629 -.629\nH .629 -.629 -.629\n')
    freeze = root / 'freeze.inp'
    freeze.write_text('$fix\n freeze: 2,4,1\n$end\n')
    for label, args, active in [('native', ['--hess'], 9), ('suite', ['--lvib'], 9),
                                ('frozen', ['--hess', '-I', str(freeze)], 6)]:
        work = root / ('methane-' + label)
        out = run(exe, methane, work, ['--gfn', '2', '--norestart', *args], success=True)
        freqs = spectrum(work / 'vibspectrum')
        if len(freqs) != 15 or sum(abs(f) > 1.0 for f in freqs) != active:
            fail(f'{label} methane: wrong vibrational dimension: {freqs}')
        if label == 'frozen' and 'atoms frozen in Hessian calc.: 1 2 4' not in ' '.join(out.split()):
            fail('native freeze mask did not retain the requested atoms')

    # Frozen-atom compatibility on the Hessian-based RFO path: the first
    # atom starts away from the origin and must remain fixed after optimization.
    # A fresh directory plus --norestart makes restart state irrelevant.
    fixfile = root / "freeze.xcontrol"
    fixfile.write_text("$fix\natoms: 1\n$end\n")
    frozen_xyz = root / "frozen.xyz"
    frozen_xyz.write_text("3\nshifted oxygen\nO 0.1 0.2 0.3\nH 0.858 0.2 0.804\nH -0.658 0.2 0.804\n")
    frozen = root / "frozen-opt"
    run(exe, frozen_xyz, frozen, ["--gfn", "2", "--lopt", "--lopt-engine", "rfo",
                                  "--norestart", "--input", str(fixfile)],
        success=True)
    final_xyz = (frozen / "xtbopt.xyz").read_text().splitlines()
    fixed_xyz = [float(v) for v in final_xyz[2].split()[1:4]]
    if max(abs(a-b) for a, b in zip(fixed_xyz, (0.1, 0.2, 0.3))) > 1e-10:
        fail(f"RFO moved the frozen atom: {fixed_xyz}")

    # Regression for the failed-optimization contract: no successful frequency
    # artifacts/document may escape when --ohess exhausts its one-step budget.
    distorted = root / "distorted.xyz"
    distorted.write_text("3\ndistorted water\nO 0 0 0\nH 1.22 0 0\nH -0.38 1.13 0.1\n")
    for method in ("ancopt", "fire"):
        d = root / f"ohess-{method}"
        out = run(exe, distorted, d, ["--gfn", "2", "--ohess", "--method", method,
                                      "--cycles", "1", "--norestart", "--ljson"], success=False)
        if "FAILED TO CONVERGE" not in out:
            fail(f"--ohess {method} failure did not report non-convergence")
        forbidden = ("hessian", "vibspectrum", "vib_normal_modes", "g98.out", "landscape_vib.json")
        if any((d / name).exists() for name in forbidden):
            fail(f"failed --ohess {method} wrote a frequency/success artifact")
        for path in d.glob("landscape_*.json"):
            document = json.loads(path.read_text())
            if document.get("converged") is True or document.get("status_name") in ("ok", "success"):
                fail(f"failed --ohess {method} wrote successful JSON")

    # The legacy --opt route remains independent; lancopt is expected to
    # converge on this geometry even with the same one-cycle request.
    optdir = root / "legacy-opt"
    run(exe, distorted, optdir, ["--gfn", "2", "--opt", "--method", "ancopt",
                                 "--cycles", "1", "--norestart"], success=True)
    lancdir = root / "ohess-lancopt"
    run(exe, distorted, lancdir, ["--gfn", "2", "--ohess", "--method", "lancopt",
                                  "--cycles", "1", "--norestart"], success=True)
    if not (lancdir / "vibspectrum").is_file():
        fail("converged --ohess lancopt did not produce frequencies")

    print(f"PASS: projected Hessian delta {max_delta:.3g} Eh/bohr^2; non-stationary "
          f"projection delta {projection_delta:.3g}, frequency delta {frequency_delta:.3g} cm^-1; "
          "file-source frequencies/mode subspace agree; failure and legacy routes checked")


if __name__ == "__main__":
    main()
