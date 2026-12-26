#!/usr/bin/env python3
"""Exercise calculator/task capability declarations and conservative preflight."""

from __future__ import annotations

import os
from pathlib import Path
import subprocess
import sys
import tempfile


def run(executable: str, root: Path, args: list[str], cwd: Path) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    env.update(XTBPATH=str(root), OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1")
    return subprocess.run(
        [executable, *args], cwd=cwd, env=env, text=True,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90, check=False
    )


def rejected(executable: str, root: Path, cwd: Path, args: list[str], text: str) -> None:
    result = run(executable, root, args, cwd)
    if result.returncode == 0 or text not in result.stdout:
        raise AssertionError(
            f"expected early refusal containing {text!r}, exit={result.returncode}\n{result.stdout}"
        )
    if 'Unsupported task/backend/boundary combination' not in result.stdout:
        raise AssertionError(f'missing preflight checkpoint: {result.stdout}')
    if "TOTAL ENERGY" in result.stdout or "SCC iter" in result.stdout:
        raise AssertionError("capability refusal happened after a calculation started")


def main() -> int:
    executable = str(Path(sys.argv[1]).resolve())
    root = Path(sys.argv[2]).resolve()
    geometry = str(root / "assets/inputs/coord/quartz.3d.coord")
    molecule = str(root / "assets/inputs/coord/caffeine.coord")

    with tempfile.TemporaryDirectory(prefix="oxtb-capability-") as temp:
        cwd = Path(temp)
        fix = cwd / "fix.inp"
        fix.write_text("$fix\n atoms: 1\n$end\n", encoding="utf-8")

        methods = run(executable, root, ["--help", "--methods"], cwd)
        if methods.returncode != 0:
            raise AssertionError(f"methods help failed\n{methods.stdout}")
        required_method_text = (
            "GFN0-xTB", "GFN1-xTB", "GFN2-xTB", "GFN-FF", "g-xTB", "optional/other",
            "Polar = polarizability", "periodic cell: energy + gradient + stress + PBC",
            "unknown is not a refusal", "num-Hessian: energy + gradient (numerical Hessian)",
            "Periodic cell optimisation", "Native periodic GFN1-xTB and GFN2-xTB calculations are deprecated and unsupported.",
        )
        for text in required_method_text:
            if text not in methods.stdout:
                raise AssertionError(f"methods help lacks capability declaration {text!r}\n{methods.stdout}")

        periodic = run(executable, root, ["--help", "--periodic"], cwd)
        if periodic.returncode != 0 or "GFN-FF" not in periodic.stdout:
            raise AssertionError(f"periodic help omits shared calculator policy\n{periodic.stdout}")

        # The combinations below are generated from the declared built-in
        # backends and native task classes: the two known unsupported methods
        # reject all native energy/derivative entry points, while the other
        # built-ins are not given that restriction. Suite tasks reject PBC for
        # every backend because the task implementation itself is molecular.
        selectors = {"GFN0-xTB": "0", "GFN1-xTB": "1", "GFN2-xTB": "2", "GFN-FF": "ff"}
        rows = {parts[0]: parts[1:] for parts in map(str.split, methods.stdout.splitlines())
                if len(parts) == 9 and parts[0] in (*selectors, 'g-xTB', 'optional/other')}
        if set(rows) != {*selectors, 'g-xTB', 'optional/other'}:
            raise AssertionError(f'incomplete calculator table: {rows}')
        if rows['optional/other'] != ['unknown'] * 8 or rows['g-xTB'] != ['yes'] * 2 + ['no'] * 6:
            raise AssertionError(f'incorrect backend scope: {rows}')
        denied = {method for name, method in selectors.items() if rows[name][3] == 'no'}
        if denied != {'1', '2'}:
            raise AssertionError(f'native periodic restrictions changed: {denied}')
        for method in sorted(denied):
            for task in ("--sp", "--grad", "--hess"):
                rejected(executable, root, cwd,
                         [geometry, "--gfn", method, task, "--norestart"],
                         "Native periodic GFN1-xTB and GFN2-xTB calculations are deprecated and unsupported.")
        # A separate control file keeps the quartz $user-defined bonds metadata
        # out of the g-xTB xcontrol allowlist check, reaching the PBC guard.
        empty = cwd / 'empty.inp'
        empty.write_text('$end\n', encoding='utf-8')
        rejected(executable, root, cwd, [geometry, '--gxtb', '--sp', '-I', str(empty)], '3D nonperiodic molecule')

        for method in ("0", "1", "2", "ff"):
            rejected(executable, root, cwd,
                     [geometry, "--gfn", method, "--lopt", "--norestart"],
                     "does not support periodic boundary conditions")

        allowed = run(executable, root, [geometry, "--gfn", "ff", "--sp", "--norestart"], cwd)
        if allowed.returncode != 0 or "TOTAL ENERGY" not in allowed.stdout:
            raise AssertionError(f"periodic GFN-FF single point regressed\n{allowed.stdout}")
        allowed_gfn0 = run(executable, root, [geometry, "--gfn", "0", "--sp", "--norestart"], cwd)
        if allowed_gfn0.returncode != 0 or "TOTAL ENERGY" not in allowed_gfn0.stdout:
            raise AssertionError(f"preflight overclaimed periodic GFN0 support\n{allowed_gfn0.stdout}")

        rejected(executable, root, cwd,
                 [molecule, "--lirc", "--input", str(fix)],
                 "the reaction path (--lirc) does not support $fix")
        rejected(executable, root, cwd,
                 [molecule, "--lts", "--lts-method", "neb", "--lts-product", molecule,
                  "--input", str(fix)],
                 "the band searches (--lts-method neb|cineb|autoneb|string|gsm) do not support $fix")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
