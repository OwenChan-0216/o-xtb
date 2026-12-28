#!/usr/bin/env python3
"""Single-thread g-xTB CLI latency and projected-curvature errors (not a CI timing gate)."""
import argparse
import json
import math
import os
from pathlib import Path
import random
import statistics
import subprocess
import tempfile
import time

# Coordinates in angstrom, no optimization or change of electronic state.
CASES = {
    'H2O': (0, 'O 0 0 0\nH .96 0 0\nH -.24 .93 0'),
    'O2': (2, 'O 0 0 0\nO 1.21 0 0'),
    'HCN': (0, 'H -1.04 .18 -.09\nC 0 0 0\nN 1.15 .04 .08'),
    'NH3': (0, 'N 0 0 .38\nH .94 0 0\nH -.47 .81406388 0\nH -.47 -.81406388 0'),
    'CH3OH': (0, 'C -.714 0 0\nO .714 0 0\nH -1.08 1.03 0\nH -1.08 -.515 .89\nH -1.08 -.515 -.89\nH 1.02 .91 0'),
}


def read_outputs(folder, n):
    h = (folder/'hessian').read_text().split()
    matrix = [float(token) for token in h if not token.startswith('$')]
    lines = (folder/'vibspectrum').read_text().splitlines()
    freq = [float(row[-3]) for row in map(str.split, lines) if row and row[0].isdigit()]
    if len(matrix) != (3*n)**2 or len(freq) != 3*n or not all(map(math.isfinite, matrix+freq)):
        raise ValueError(f'invalid Hessian or spectrum: {folder}')
    return matrix, sorted(freq)


def run(exe, folder, xyz, spin, flags, source, native=False):
    lines = xyz.splitlines()
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        path = Path(tmp)
        (path/'mol.xyz').write_text(f'{len(lines)}\n\n{xyz}\n')
        env = dict(os.environ, OMP_NUM_THREADS='1', OPENBLAS_NUM_THREADS='1', MKL_NUM_THREADS='1',
                   HOME=tmp, XTBPATH=tmp)
        cmd = [exe, 'mol.xyz', '--gxtb', '--uhf', str(spin), '--norestart',
               '--hess' if native else '--lvib', *flags]
        start = time.perf_counter_ns()
        proc = subprocess.run(cmd, cwd=tmp, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True, timeout=300)
        elapsed = (time.perf_counter_ns()-start)/1e6
        if proc.returncode:
            raise RuntimeError(proc.stdout[-1800:])
        if source != 'numerical' and 'g-xTB Hessian: '+source+';' not in proc.stdout:
            raise RuntimeError('requested curvature not evaluated')
        return elapsed, read_outputs(path, len(lines))


def benchmark(args, name, folder):
    spin, xyz = CASES[name]
    def calc(exe, method='numerical', step=None, acc=None):
        native = args.native and not (step or acc)
        selector = '--hess-source' if native else '--lvib-hessian'
        flags = [] if method == 'numerical' else [selector, method]
        if step:
            flags += ['--lvib-hess-step', step]
        if acc:
            flags += ['--lvib-sccacc', acc]
        return run(exe, folder, xyz, spin, flags, method, native)

    # Frequencies are printed to 0.01 cm^-1; use the finer grid spectrum,
    # not extrapolation of rounded eigenvalues. Only the matrix is extrapolated.
    if not args.native:
        _, (h1, _) = calc(args.exe, step='.002', acc='1e-7')
        _, (h2, fref) = calc(args.exe, step='.001', acc='1e-7')
        href = [(4*b-a)/3 for a, b in zip(h1, h2)]
    configs = {'old': (args.baseline,), 'numerical': (args.exe,),
               'tight_fd': (args.exe, 'numerical', '.001', '1e-7'),
               'response': (args.exe, 'response'), 'analytic': (args.exe, 'analytic')}
    if args.native:
        # Only Suite exposes independent step and SCC controls.
        del configs['tight_fd']
        if args.official:
            configs['official'] = (args.official.resolve(),)
    if args.sweep:
        for acc in ['.3', '.01', '.0001', '1e-7']:
            for method in ('numerical', 'analytic'):
                configs[method+':'+acc] = (args.exe, method, None, acc)
        configs['response:.001'] = (args.exe, 'response', '.001', '1e-7')
    output, errors, samples = {}, {}, {}
    for key, spec in configs.items():
        try:
            _, output[key] = calc(*spec)  # warm-up
        except RuntimeError as exc:
            if not key.startswith('analytic:') or 'stationary SCF reference' not in str(exc):
                raise
            errors[key] = 'nonstationary reference refused'
            continue
        samples[key] = []
    if args.native:
        # Native projection differs, notably for linear molecules. Report
        # differences to legacy output, NOT an error against Suite curvature.
        href, fref = output['old']
    if output['old'] != output['numerical']:
        raise ValueError('baseline and current default printed results differ')
    rng = random.Random(76)
    order = list(samples)
    for _ in range(args.runs):
        rng.shuffle(order)
        for key in order:
            elapsed, result = calc(*configs[key])
            if result != output[key]:
                raise ValueError('non-reproducible '+key)
            samples[key].append(elapsed)
    rows = {}
    for key, values in samples.items():
        h, f = output[key]
        rows[key] = dict(ms=values, median_ms=statistics.median(values),
                         old_over_new=statistics.median(samples['old'])/statistics.median(values),
                         max_H_Eh_bohr2=max(abs(a-b) for a, b in zip(h, href)),
                         max_freq_cm1=max(abs(a-b) for a, b in zip(f, fref)))
    if args.official:
        ho, fo = output['official']
        for key in ('numerical', 'analytic', 'response'):
            h, f = output[key]
            rows[key].update(official_over_new=rows['official']['median_ms']/rows[key]['median_ms'],
                             vs_official_H=max(abs(a-b) for a, b in zip(h, ho)),
                             vs_official_freq=max(abs(a-b) for a, b in zip(f, fo)))
    return dict(case=name, route='native' if args.native else 'suite',
                reference='old native numerical' if args.native else 'Richardson H, fine-grid frequencies',
                results=rows, refused=errors)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('exe', type=Path)
    parser.add_argument('--baseline', type=Path, help='old binary; default: same binary, numerical source')
    parser.add_argument('--runs', type=int, default=7)
    parser.add_argument('--official', type=Path, help='also time official g-xtb 2.0.1 (native only)')
    group = parser.add_mutually_exclusive_group()
    group.add_argument('--sweep', action='store_true')
    group.add_argument('--native', action='store_true', help='time --hess instead of --lvib')
    parser.add_argument('--only', choices=CASES)
    args = parser.parse_args()
    if args.official and not args.native:
        parser.error('--official requires --native')
    if args.runs < 1:
        parser.error('runs must be positive')
    args.exe = args.exe.resolve()
    args.baseline = (args.baseline or args.exe).resolve()
    with tempfile.TemporaryDirectory() as folder:
        for name in ([args.only] if args.only else CASES):
            print(json.dumps(benchmark(args, name, folder)), flush=True)
