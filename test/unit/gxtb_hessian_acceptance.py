#!/usr/bin/env python3
"""Independent CLI acceptance checks for g-xTB analytic Hessians.

The numerical reference is Richardson extrapolation of two cold, central-FD
Hessians (h and h/2), not a second call to the analytic Hessian provider.
"""
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile

EXE = Path(sys.argv[1]).resolve()
ENV = dict(os.environ, OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1")

CASES = (
    ("water-0K", "3\n\nO 0 0 0\nH .96 0 0\nH -.24 .93 0\n", ()),
    ("oxygen-open-shell", "2\n\nO 0 0 -0.6\nO 0 0 0.6\n", ("--uhf", "2")),
    ("bent-HCN", "3\n\nH 0 0 -1.04\nC 0 0 0\nN .18 0 1.14\n", ()),
    ("water-15000K", "3\n\nO 0 0 0\nH .96 0 0\nH -.24 .93 0\n", ("--etemp", "15000")),
    ("ammonium", "5\n\nN 0 0 0\nH .94 0 0\nH -.31 .89 0\nH -.31 -.445 .77\nH -.31 -.445 -.77\n", ("--chrg", "1", "--uhf", "0")),
)


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def number(token):
    try:
        value = float(token)
    except ValueError:
        return None
    return value if math.isfinite(value) else None


def run(root, case, source, step, extra, no_project):
    work = root / (case + "-" + source + "-" + step + ("-raw" if no_project else "-projected"))
    work.mkdir()
    (work / "input.xyz").write_text(next(xyz for name, xyz, _ in CASES if name == case))
    args = [str(EXE), "input.xyz", "--gxtb", "--norestart", "--lvib",
            "--lvib-sccacc", "1e-7", "--lvib-hessian", source,
            "--lvib-hess-step", step, *extra]
    if no_project:
        args.append("--lvib-no-project")
    result = subprocess.run(args, cwd=work, env=dict(ENV, HOME=str(work), XTBPATH=str(work)),
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                            timeout=180)
    require(result.returncode == 0,
            f"{case} {source} h={step}: CLI exit {result.returncode}: {result.stdout[-1000:]}")
    require("normal termination of oxtb" in result.stdout,
            f"{case} {source} h={step}: missing normal termination")
    if source == 'analytic':
        require('g-xTB Hessian: analytic;' in result.stdout, f'{case}: missing analytic evaluation')
    matrix = [number(token) for token in (work / 'hessian').read_text().split() if not token.startswith('$')]
    require(None not in matrix, f'{case}: invalid matrix element')
    n = 3 * int((work / "input.xyz").read_text().splitlines()[0])
    require(len(matrix) == n * n, f"{case}: Hessian has {len(matrix)} elements, expected {n*n}")
    frequencies = []
    for line in (work / "vibspectrum").read_text().splitlines():
        fields = line.split()
        if fields and fields[0].isdigit() and len(fields) >= 3:
            value = number(fields[-3])
            if value is not None:
                frequencies.append(value)
    require(len(frequencies) == n, f"{case}: expected {n} frequencies, got {len(frequencies)}")
    return matrix, frequencies, work


def modes(path, n):
    """Read TURBOMOLE mode columns; sign is intentionally not significant."""
    vectors = [[None] * n for _ in range(n)]
    for line in (path / "vib_normal_modes").read_text().splitlines():
        fields = line.split()
        if len(fields) < 3 or not fields[0].isdigit() or not fields[1].isdigit():
            continue
        coordinate, block = int(fields[0]) - 1, int(fields[1]) - 1
        values = [number(x) for x in fields[2:]]
        require(all(x is not None for x in values), f"non-finite mode in {path}")
        first_mode = 5 * block
        require(coordinate < n and first_mode + len(values) <= n,
                f"{path}: malformed normal-mode row")
        for offset, value in enumerate(values):
            vectors[first_mode + offset][coordinate] = value
    result = []
    for index, vector in enumerate(vectors):
        require(all(x is not None for x in vector),
                f"{path}: mode {index+1} is incomplete")
        norm = math.sqrt(sum(x*x for x in vector))
        require(norm > 0.0, f"{path}: zero normal mode")
        result.append([x / norm for x in vector])
    return result


def stable_overlap_check(label, fa, ma, fb, mb):
    # These fixtures have separated non-soft modes. Check both frequency
    # correspondence and sign-invariant directions, not arbitrary permutations.
    ia = [i for i, f in enumerate(fa) if abs(f) >= 100.0]
    ib = [i for i, f in enumerate(fb) if abs(f) >= 100.0]
    require(len(ia) == len(ib), f"{label}: stable mode count differs: {len(ia)} vs {len(ib)}")
    require(ia, f"{label}: no non-soft modes")
    min_overlap = 1.0
    for i, j in zip(ia, ib):
        overlap = abs(sum(x*y for x, y in zip(ma[i], mb[j])))
        min_overlap = min(min_overlap, overlap)
        require(overlap >= 0.995, f"{label}: mode overlap {overlap:.8f} below 0.995")
    return min_overlap


def main(root):
    max_matrix_error = 0.0
    max_frequency_error = 0.0
    min_mode_overlap = 1.0
    for name, xyz, extra in CASES:
        # O2 is the raw-matrix sentinel: no rigid projection is possible to
        # hide in its one-dimensional stretch, while the five rigid modes are
        # explicitly present in the output. Other systems use the supported
        # projected analysis route (the unprojected nonlinear water route
        # currently refuses mode classification).
        raw = name == "oxygen-open-shell"
        ana, fa, wa = run(root, name, "analytic", "0.001", extra, raw)
        coarse, _, wc = run(root, name, "numerical", "0.002", extra, raw)
        fine, ff, wf = run(root, name, "numerical", "0.001", extra, raw)
        richardson = [(4.0*y-x)/3.0 for x, y in zip(coarse, fine)]
        error = max(abs(x-y) for x, y in zip(ana, richardson))
        max_matrix_error = max(max_matrix_error, error)
        require(error <= 1.0e-8,
                f"{name}: analytic vs cold-FD Richardson Hessian max error {error:.3e} Eh/bohr^2")
        stable_a = [i for i, f in enumerate(fa) if abs(f) >= 100.0]
        stable_b = [i for i, f in enumerate(ff) if abs(f) >= 100.0]
        require(len(stable_a) == len(stable_b), f"{name}: stable frequency count differs")
        ferror = max(abs(fa[i] - ff[j]) for i, j in zip(stable_a, stable_b)) if stable_a else 0.0
        max_frequency_error = max(max_frequency_error, ferror)
        require(ferror <= 0.05,
                f"{name}: analytic vs Richardson-stencil stable frequency error {ferror:.4f} cm^-1")
        overlap = stable_overlap_check(name, fa, modes(wa, len(fa)), ff, modes(wf, len(ff)))
        min_mode_overlap = min(min_mode_overlap, overlap)
        if raw:
            # For the O-O axis along z, rotation about x is the normalized
            # Cartesian vector (0,1,0,0,-1,0). A nonzero curvature here proves
            # the on-disk matrix was not rigid-mode projected.
            require(sum(abs(f) < 100.0 for f in fa) == 5,
                    f"{name}: --lvib-no-project did not retain five rigid roots: {fa}")
            rotation_x = [0.0, 2**-0.5, 0.0, 0.0, -(2**-0.5), 0.0]
            curvature = sum(rotation_x[i] * ana[i*6+j] * rotation_x[j]
                            for i in range(6) for j in range(6))
            require(curvature > 1.0e-4,
                    f"{name}: raw Hessian lost rotational curvature ({curvature:.3e})")
        print(f"{name}: max|H_analytic-H_Richardson|={error:.3e} Eh/bohr^2; "
              f"max stable |df|={ferror:.4g} cm^-1; min |mode overlap|={overlap:.8f}")
    print(f"summary: max Hessian error={max_matrix_error:.3e} Eh/bohr^2; "
          f"max stable frequency error={max_frequency_error:.4g} cm^-1; "
          f"minimum sign-invariant mode overlap={min_mode_overlap:.8f}")


with tempfile.TemporaryDirectory(prefix="gxtb-hessian-acceptance-") as temporary:
    main(Path(temporary))
