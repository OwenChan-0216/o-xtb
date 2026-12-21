# SPDX-License-Identifier: LGPL-3.0-or-later
"""Check the program-convention SCF derivative against independent references."""
import json
import math
import subprocess
import sys
from pathlib import Path

NUMBERS = dict(H=1, C=6, N=7, O=8, Na=11, Cl=17, Br=35, Ce=58, Fr=87, Lr=103)
CASES = json.loads((Path(__file__).resolve().parents[1] / 'inputs/gxtb/reference.json').read_text())


def atoms(case):
    return [(NUMBERS[s], *map(float, r)) for s, *r in map(str.split, case['xyz_angstrom'])]


def job(case, xyz, mode=2, acc=0.01, temp=0, limit=250):
    return (f"{mode} {len(xyz)} {case['charge']} {case['uhf']} {acc} {temp} {limit}\n" +
            ''.join(' '.join(map(str, row)) + '\n' for row in xyz))


def run(text):
    out = subprocess.run([sys.argv[1]], text=True, input=text, stdout=subprocess.PIPE, check=True)
    values = list(map(float, out.stdout.split()))
    if not all(map(math.isfinite, values)):
        raise ValueError('non-finite output')
    return values


def check(label, actual, expected, tol):
    if len(actual) != len(expected):
        raise ValueError(f'{label}: incorrect output length')
    err = max(abs(x-y) for x, y in zip(actual, expected))
    print(label, f'{err:.4g}')
    if not err <= tol:
        raise ValueError(f'{label}: {err} exceeds {tol}')


def rotate(v):
    # Proper rotation with no Cartesian axis preserved.
    x, y, z = v
    return [(x+2*y+2*z)/3, (2*x+y-2*z)/3, (-2*x+2*y-z)/3]


def official(case):
    name = case['name']
    xyz = atoms(case)
    e, *g = run(job(case, xyz))
    check(name+' energy', [e], [case['energy_Eh']], 1e-8)
    check(name+' gradient', g, sum(case['gradient_Eh_per_bohr'], []), 1e-7)
    check(name+' net force', [sum(g[i::3]) for i in range(3)], [0]*3, 1e-10)
    torque = [sum(r[j+1]*g[3*a+k]-r[k+1]*g[3*a+j] for a,r in enumerate(xyz))
              for j,k in [(1,2),(2,0),(0,1)]]
    check(name+' torque (Eh Å/bohr)', torque, [0]*3, 1e-7)
    rotated = [(z, *rotate(r)) for z,*r in reversed(xyz)]
    er, *gr = run(job(case, rotated))
    check(name+' rotated/reversed energy', [er], [e], 1e-8)
    check(name+' rotated/reversed gradient', gr,
          sum([rotate(g[i:i+3]) for i in range(len(g)-3,-1,-3)], []), 1e-7)


def differences(case, temp=0):
    # Independent SCF energies, no reuse of orbitals or analytic gradient code.
    xyz = [[z, *(x/0.5291772109 for x in r)] for z,*r in atoms(case)]
    label = f"{case['name']} {temp} K"
    def point(mode):
        return job(case, xyz, mode, 1e-5, temp)
    _, *g = run(point(1))
    for h in (0.002, 0.001):
        lines = []
        for atom in xyz:
            for k in (1,2,3):
                x = atom[k]
                for offset in (-2,-1,1,2):
                    atom[k] = x + h*offset
                    lines.append(point(0))
                atom[k] = x
        es = run(''.join(lines))
        if len(es) != len(lines):
            raise ValueError('incomplete finite-difference stencil')
        fd = [((a-d)+8*(c-b))/(12*h) for a,b,c,d in zip(*[iter(es)]*4)]
        check(f'{label} FD h={h}', g, fd, 1e-6)


if __name__ == '__main__':
    cases = {c['name']: c for c in CASES}
    if set(cases) != {'water','HCN','NaCl','NH4+','OH','Br2','dimer','CeCl3','FrH','LrCl3'}:
        raise ValueError('incomplete official gradient coverage')
    for case in CASES:
        official(case)
    # Deliberately loose *official* water SCF: the last Fock input and
    # output are distinct enough to catch using the wrong moment potentials.
    water = cases['water']
    e, *g = run(job(water, atoms(water), acc=100))
    check('loose water energy', [e], [-76.437538340792], 1e-8)
    check('last input potentials', g, [
        -1.6026076898841e-3, -2.6161037273771e-3, -7.1201864140197e-18,
        -1.8148536448730e-3, 3.1717755526471e-3, 2.2206086173493e-17,
        3.4174613347573e-3, -5.5567182526999e-4, -1.5085899759474e-17], 1e-7)
    for name in ('water','HCN','dimer','OH','NaCl','NH4+','LrCl3'):
        differences(cases[name])
    differences(cases['water'], 5000)
    text = job(cases['water'], atoms(cases['water']), limit=1)
    failure = subprocess.check_output([sys.argv[1]], input=text, text=True).split()
    if failure != ['ERROR', 'F', '1']:
        raise ValueError(f'gradient returned after failed SCF: {failure}')
