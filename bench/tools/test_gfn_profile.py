#!/usr/bin/env python3
"""Check cold GFN phase timing against the ordinary CLI and the disabled probe."""
import argparse
import json
import math
import os
from pathlib import Path
import subprocess
import tempfile

from bench_observe import observe
from benchmark import ROOT, THREADS, METHODS

WATER = 'bench/inputs/water.xyz'
ADDUCT = 'examples/structures/anthracene_maleic_anhydride/product.xyz'
QUARTZ = 'assets/inputs/coord/quartz.3d.coord'
TAXOL = 'assets/inputs/xyz/taxol.xyz'
PREFIX = {'gfn0': 'peeq.', 'gfn1': 'scc.', 'gfn2': 'scc.', 'gfnff': 'ff.'}


def invoke(work, argv):
    env = dict(os.environ, **THREADS, XTBPATH=str(ROOT), HOME=str(work), XTBHOME=str(work))
    proc = subprocess.run(argv, cwd=work, env=env, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, errors='replace', timeout=120)
    return proc.returncode, proc.stdout[-1500:]


def reference(exe, method, path, spin):
    args = ['--grad', '--uhf', str(spin)]
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        code, log = invoke(work, [exe, path, *METHODS[method], *args, '--norestart', '--ljson'])
        if code:
            raise AssertionError(f'{method} reference exit {code}: {log}')
        obs = observe(work, dict(method=method, task='grad', args=args))
        return [obs['energy']] + [obs[f'gradient_{i}'] for i in range(3*int(obs['n_atoms']))]


def validate(p, method, periodic=False):
    if p['success'] is not True:
        raise AssertionError('profile did not report success')
    sections = {row['name']: row for row in p['sections']}
    if len(sections) != len(p['sections']) or sections['total']['calls'] != 1:
        raise AssertionError('expected unique labels and one root')
    for name, row in sections.items():
        inclusive, exclusive = row['inclusive_s'], row['exclusive_s']
        if not (row['calls'] >= 1 and 0 <= exclusive <= inclusive and math.isfinite(inclusive)):
            raise AssertionError(f'bad timing: {name}')
    total = sections['total']['inclusive_s']
    if total <= 0 or not math.isclose(sum(row['exclusive_s'] for row in sections.values()),
                                      total, rel_tol=1e-9, abs_tol=1e-9):
        raise AssertionError('exclusive time does not partition the root')
    required = {'singlepoint', 'io.read', 'io.write', 'init.'+method}
    if method in ('gfn1', 'gfn2'):
        required.update({'scc.integrals', 'scc.solver_initialization', 'scc.loop', 'scc.gradient',
                         'scc.virtual_backtransform', 'scc.gradient.density_and_integrals'})
        history = p['scf_history']
        counters = p['counters']
        count = counters.get('scc.iterations', 0)
        n = counters['nao']
        occupied = counters['scc.occupied_columns']
        final = counters['scc.final_occupied_columns']
        virtual = counters['scc.virtual_columns']
        if not (counters['scc.spectrum_columns'] == n * count and
                0 < final < n and final + virtual == n and
                count - 1 <= occupied - final <= (count - 1) * n):
            raise AssertionError(f'{method}: inconsistent SCC column counts')
        if not history or len(history) != count:
            raise AssertionError('incomplete SCC history')
        for i, row in enumerate(history, 1):
            if (row['step'] != i or row['converged'] is not (i == count) or
                    not all(math.isfinite(row[k]) for k in ('energy', 'residual', 'elapsed_s'))):
                raise AssertionError(f'incorrect SCC history at {i}')
        for key in ('iteration', 'potential', 'fock', 'solve', 'occupations', 'backtransform',
                    'density', 'populations', 'multipoles', 'mixing'):
            expected = count - int(key == 'mixing')
            if key == 'multipoles' and method == 'gfn1':
                expected = 0
            if sections.get('scc.'+key, {}).get('calls', 0) != expected:
                raise AssertionError(f'{method}: wrong call count for {key}')
    elif method == 'gfn0':
        required.update({'peeq.total', 'peeq.d4_charges', 'peeq.d4_gradient', 'peeq.charges',
                         'peeq.integrals', 'peeq.orthogonalization', 'peeq.diagonalization',
                         'peeq.gradient', 'peeq.repulsion_gradient'})
        if periodic:
            required.update({'peeq.pbc_coordination', 'peeq.pbc_integrals', 'peeq.pbc_gradient'})
        else:
            required.update({'peeq.coordination', 'peeq.integral_build', 'peeq.h0_gradient'})
        if (p['counters'].get('peeq.pbc_evaluations', 0) != int(periodic) or
                any(name.startswith('peeq.pbc_') for name in sections) != periodic):
            raise AssertionError('incorrect periodic accounting')
    else:
        required.update({'ff.topology.input', 'ff.topology.generation_and_neighbors',
                         'ff.energy_gradient.total', 'ff.distance.dispersion_list',
                         'ff.neighbor.hbond_setup', 'ff.nonbonded.repulsion', 'ff.dispersion.d3',
                         'ff.electrostatics.charge_equilibration', 'ff.electrostatics.gradient',
                         'ff.bonded.bonds', 'ff.bonded.bend_torsion', 'ff.bonded.atm', 'ff.nonbonded.hb_xb'})
    if not required <= sections.keys():
        raise AssertionError(f'{method}: missing phases {required - sections.keys()}')
    if method in ('gfn0', 'gfnff') and p['scf_history']:
        raise AssertionError('non-SCC method returned SCC history')
    return sections


def probe(exe, method, path, spin, enabled, reject=None):
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        code, log = invoke(work, [exe, path, method, str(spin), 'on' if enabled else 'off'])
        result, report = work/'result.dat', work/'profile.json'
        if enabled != report.exists():
            raise AssertionError(f'wrong profile presence, exit {code}: {log}')
        data = json.loads(report.read_text()) if enabled else None
        if reject:
            if not (0 < code < 128 and not result.exists() and data['success'] is False and reject in log):
                raise AssertionError(f'{method} rejection failed: {log}')
            return None, None
        if code or not result.exists():
            raise AssertionError(f'{method} probe exit {code}: {log}')
        values = list(map(float, result.read_text().split()))
        if not values or not all(map(math.isfinite, values)):
            raise AssertionError('empty or non-finite result')
        return values, data


def check(args, method, path, spin):
    path = ROOT/path
    gold = reference(args.oxtb, method, path, spin)
    off, _ = probe(args.probe, method, path, spin, False)
    on, data = probe(args.probe, method, path, spin, True)
    if off != on or len(on) != len(gold):
        raise AssertionError(f'{method} {path.name}: output size or on/off mismatch')
    de = abs(gold[0]-on[0])
    dg = max(abs(a-b) for a,b in zip(gold[1:], on[1:]))
    if de > 1e-10 or dg > 1e-10:
        raise AssertionError(f'{method} {path.name}: delta energy {de}, max gradient delta {dg}')
    sections = validate(data, method, path.suffix == '.coord')
    # Large-gap water and triplet O2 have a fixed occupied width. Don't infer
    # this for arbitrary geometries or for a thermally broadened frontier.
    if method in ('gfn1', 'gfn2') and path.name in ('water.xyz', 'oxygen.xyz'):
        c = data['counters']
        width = 4 if path.name == 'water.xyz' else 7
        if (c['scc.final_occupied_columns'] != width or
                c['scc.occupied_columns'] != width * c['scc.iterations']):
            raise AssertionError(f'{method} {path.name}: wrong occupied width')
    print(f'{method} {path.name} uhf={spin}: dE={de:.2e} dG={dg:.2e} sections={len(sections)}', flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('probe', type=Path)
    parser.add_argument('oxtb', type=Path)
    parser.add_argument('--large', action='store_true', help='also check Taxol')
    args = parser.parse_args()
    args.probe, args.oxtb = args.probe.resolve(), args.oxtb.resolve()
    for method in PREFIX:
        check(args, method, WATER, 0)
        check(args, method, ADDUCT, 0)
        if args.large:
            check(args, method, TAXOL, 0)
        if method in ('gfn0', 'gfnff'):
            check(args, method, QUARTZ, 0)
        else:
            check(args, method, 'bench/inputs/oxygen.xyz', 2)
            probe(args.probe, method, ROOT/QUARTZ, 0, True, reject='do not support periodic input')
        reason = 'require UHF 0' if method in ('gfn0', 'gfnff') else 'UHF incompatible'
        probe(args.probe, method, ROOT/WATER, 1, True, reject=reason)
    print('GFN profile checks passed')


if __name__ == '__main__':
    main()
