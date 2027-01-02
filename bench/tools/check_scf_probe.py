#!/usr/bin/env python3
"""Compare cold SCF probes; reject incomplete jobs or changed electronic states."""
import argparse
import json
import math
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = [('water', 3, 0, 0, 0, 8), ('triplet_oxygen', 2, 0, 2, 0, 12),
            ('water_15000K', 3, 0, 0, 15000, 8), ('ammonium', 5, 1, 0, 0, 8),
            ('water_cluster_12', 12, 0, 0, 0, 32), ('water_cluster_24', 24, 0, 0, 0, 64)]
LIMITS = {'energy_Eh': 1e-8, 'gradient': 1e-7, 'occupations': 1e-7, 'spin_density': 1e-7}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def finite(x):
    return type(x) in (int, float) and math.isfinite(x)


def validate(row, fixture, accuracy):
    name, atoms, charge, spin, temp, electrons = fixture
    ns = 2 if spin else 1
    for k, value in [('case', name), ('n_atoms', atoms), ('charge', charge), ('uhf', spin),
                     ('spin_channels', ns), ('temperature_K', temp), ('acc', accuracy)]:
        require(row[k] == value and not isinstance(row[k], bool), f'{name}: wrong {k}')
    n = row['nao']
    require(type(n) is int and n > 0 and row['converged'] is True, f'{name}: incomplete SCF')
    require(type(row['iterations']) is int and 2 <= row['iterations'] <= 250 and
            type(row['fallbacks']) is int and 0 <= row['fallbacks'] <= row['iterations'],
            f'{name}: invalid SCF counters')
    require(finite(row['energy_Eh']), f'{name}: invalid energy')
    for key in ('max_gen_residual', 'max_S_orthogonality_defect'):
        require(finite(row[key]) and 0 <= row[key] <= 1e-10, f'{name}: failed {key}')
    for k, size in [('occupations', ns*n), ('spin_density', ns*n*n), ('gradient', 3*atoms)]:
        require(isinstance(row[k], list) and len(row[k]) == size and all(map(finite, row[k])),
                f'{name}: invalid {k}')
    occ = row['occupations']
    require(all(0 <= v <= 3-ns for v in occ), f'{name}: occupation range')
    require(abs(sum(occ)-electrons) <= 1e-7, f'{name}: electron count')
    if ns == 2:
        require(abs(sum(occ[:n])-sum(occ[n:])-spin) <= 1e-7, f'{name}: spin count')


def run(exe, xyz=None):
    fixtures = FIXTURES
    args = [str(exe.resolve())]
    if xyz:
        lines = xyz.read_text().splitlines()
        n = int(lines[0])
        electrons = sum({'C': 4, 'N': 5, 'O': 6, 'H': 1}[r.split()[0]] for r in lines[2:2+n])
        fixtures = [('xyz_input', n, 0, 0, 0, electrons)]
        args.append(str(xyz.resolve()))
    with tempfile.TemporaryDirectory() as tmp:
        env = dict(os.environ, OMP_NUM_THREADS='1', OPENBLAS_NUM_THREADS='1',
                   MKL_NUM_THREADS='1', HOME=tmp, XTBPATH=str(ROOT))
        result = subprocess.run(args, cwd=tmp, env=env, capture_output=True, text=True, timeout=240)
        require(result.returncode == 0, f'{exe} failed: {result.stdout[-400:]} {result.stderr[-400:]}')
    rows = [json.loads(line) for line in result.stdout.splitlines()]
    require(len(rows) == 2*len(fixtures), 'missing or extra SCF records')
    for i, row in enumerate(rows):
        validate(row, fixtures[i//2], (1., 1e-7)[i%2])
    return rows


def compare(a, b):
    require(a['nao'] == b['nao'], 'AO count changed')
    changes = {'energy_Eh': abs(a['energy_Eh']-b['energy_Eh'])}
    for key in ('gradient', 'occupations', 'spin_density'):
        changes[key] = max(abs(x-y) for x, y in zip(a[key], b[key], strict=True))
    return changes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('reference', type=Path)
    parser.add_argument('candidate', type=Path)
    parser.add_argument('--large', action='store_true')
    args = parser.parse_args()
    inputs = [None]
    if args.large:
        inputs.extend([ROOT/'examples/structures/anthracene_maleic_anhydride/product.xyz',
                       ROOT/'assets/inputs/xyz/taxol.xyz'])
    failures = []
    for xyz in inputs:
        for a,b in zip(run(args.reference, xyz), run(args.candidate, xyz), strict=True):
            label = f"{xyz.stem if xyz else a['case']} acc={a['acc']}"
            delta = compare(a, b)
            print(label, 'iterations', a['iterations'], b['iterations'], 'fallbacks',
                  a['fallbacks'], b['fallbacks'], 'max abs differences', delta)
            for k, limit in LIMITS.items():
                if delta[k] > limit:
                    failures.append(f'{label}: {k}')
    require(not failures, 'drift: ' + ', '.join(failures))


if __name__ == '__main__':
    main()
