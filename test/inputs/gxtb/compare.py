#!/usr/bin/env python3
"""Offline molecular oracle, not a CTest: compare official 2.0.1 or axtb to pinned E/g.

Run with --official /path/to/xtb or --axtb /path/to/axtb. No automatic rebaselining.
"""
import argparse
import json
import math
import os
from pathlib import Path
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def evaluate(exe, official, case):
    atoms = case['xyz_angstrom']
    flags = ['--gxtb', '--norestart'] if official else ['--method', 'gxtb-v2.0.1', '--conventions', 'gxtb']
    flags.extend(['--grad', '--acc', '0.01', '--chrg', str(case['charge']), '--uhf', str(case['uhf'])])
    with tempfile.TemporaryDirectory() as tmp:
        env = dict(os.environ, HOME=tmp, OMP_NUM_THREADS='1', MKL_NUM_THREADS='1', OPENBLAS_NUM_THREADS='1',
                   XTBPATH=str(exe.parents[1] / 'share' / 'xtb'))
        work = Path(tmp)
        (work / 'input.xyz').write_text('\n'.join([str(len(atoms)), case['name'], *atoms, '']))
        p = subprocess.run([exe, 'input.xyz', *flags], cwd=work, env=env, timeout=90,
                           text=True, capture_output=True, check=True)
        if official:
            if 'normal termination of xtb' not in p.stderr + p.stdout:
                raise ValueError('no normal termination marker')
            energy = float(re.search(r'TOTAL ENERGY\s+([-0-9.E+]+)', p.stdout)[1])
            lines = (work / 'gradient').read_text().splitlines()
            symbols = [line.split()[-1].lower() for line in lines[2:2+len(atoms)]]
            if symbols != [a.split()[0].lower() for a in atoms]:
                raise ValueError('gradient atom order mismatch')
            grad = [list(map(float, line.split())) for line in lines[2+len(atoms):2+2*len(atoms)]]
        else:
            data = json.loads(p.stdout)
            energy, grad = data['energy'], data['gradient']
        validate(energy, grad, len(atoms))
        return energy, grad


def validate(energy, grad, n):
    if (not math.isfinite(energy) or len(grad) != n or
            any(len(row) != 3 or not all(map(math.isfinite, row)) for row in grad)):
        raise ValueError('invalid energy or gradient')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument('--official', type=Path)
    group.add_argument('--axtb', type=Path)
    args = parser.parse_args()
    exe = (args.official or args.axtb).resolve(strict=True)
    cases = json.loads((HERE / 'reference.json').read_text())
    if len({case['name'] for case in cases}) != 10:
        raise SystemExit('expected 10 distinct molecular fixtures')
    failed = False
    for case in cases:
        e, g = evaluate(exe, args.official is not None, case)
        reference = case['gradient_Eh_per_bohr']
        validate(case['energy_Eh'], reference, len(case['xyz_angstrom']))
        de = abs(e - case['energy_Eh'])
        dg = max(abs(x-y) for a, b in zip(g, reference) for x, y in zip(a, b))
        print(f"{case['name']}: |dE|={de:.3e} max|dg|={dg:.3e}")
        failed |= de > 1e-8 or dg > 1e-7
    if failed:
        raise SystemExit('reference mismatch')


if __name__ == '__main__':
    main()
