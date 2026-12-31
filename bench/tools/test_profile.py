#!/usr/bin/env python3
"""Acceptance checks for the standalone oxtb-profile executable.

Usage: python3 bench/tools/test_profile.py /path/to/oxtb-profile [--quick]
"""
import argparse
import json
import math
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
import time

from bench_gxtb_hessian import CASES

SOURCES = ('gradient', 'numerical', 'response', 'analytic')


def xyz_text(xyz):
    atoms = xyz.splitlines()
    return f'{len(atoms)}\n\n{xyz}\n'


def invoke(exe, case_name, source, enabled, timeout=300):
    spin, xyz = CASES[case_name]
    with tempfile.TemporaryDirectory(prefix='oxtb-profile-') as tmp:
        work = Path(tmp)
        (work / 'input.xyz').write_text(xyz_text(xyz))
        env = dict(os.environ, OMP_NUM_THREADS='1', OPENBLAS_NUM_THREADS='1',
                   MKL_NUM_THREADS='1', BLIS_NUM_THREADS='1', VECLIB_MAXIMUM_THREADS='1',
                   NUMEXPR_NUM_THREADS='1', HOME=tmp)
        command = [str(exe), 'input.xyz', source, str(spin), 'on' if enabled else 'off']
        started = time.perf_counter()
        proc = subprocess.run(command, cwd=work, env=env, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, text=True, timeout=timeout)
        elapsed = time.perf_counter() - started
        result_path = work / 'result.dat'
        profile_path = work / 'profile.json'
        result = result_path.read_text().split() if result_path.is_file() else None
        profile = None
        profile_error = None
        if profile_path.is_file():
            try:
                profile = json.loads(profile_path.read_text())
            except (ValueError, OSError) as exc:
                profile_error = str(exc)
        return proc.returncode, result, profile, profile_error, elapsed, proc.stdout[-2000:]


def validate_result(value, label):
    if not value:
        raise AssertionError(f'{label}: missing or empty result.dat')
    try:
        numbers = [float(token) for token in value]
    except ValueError as exc:
        raise AssertionError(f'{label}: non-numeric result.dat token') from exc
    if not all(math.isfinite(number) for number in numbers):
        raise AssertionError(f'{label}: non-finite result.dat value')
    return numbers


def validate_profile(profile, source, n_atoms, label):
    if not isinstance(profile, dict) or profile.get('success') is not True:
        raise AssertionError(f'{label}: profile.json must report success=true')
    sections = profile.get('sections')
    if not isinstance(sections, list):
        raise AssertionError(f'{label}: sections must be an array')
    for index, section in enumerate(sections):
        where = f'{label}: sections[{index}]'
        if not isinstance(section, dict) or not isinstance(section.get('name'), str):
            raise AssertionError(f'{where}: missing string name')
        calls = section.get('calls')
        if isinstance(calls, bool) or not isinstance(calls, int) or calls < 0:
            raise AssertionError(f'{where}: calls must be a non-negative integer')
        for key in ('inclusive_s', 'exclusive_s'):
            value = section.get(key)
            if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0:
                raise AssertionError(f'{where}: {key} must be finite and non-negative')
        if calls < 1 or section['exclusive_s'] > section['inclusive_s']:
            raise AssertionError(f'{where}: invalid timer accounting')
    by_name = {s['name']: s for s in sections}
    total = by_name['total']['inclusive_s']
    if len(by_name) != len(sections) or total <= 0 or not math.isclose(
            sum(s['exclusive_s'] for s in sections), total, abs_tol=1.e-9):
        raise AssertionError(f'{label}: exclusive times do not partition total')
    counters = profile['counters']
    if any(type(value) is not int or value < 0 for value in counters.values()):
        raise AssertionError(f'{label}: invalid counters')
    if profile['metrics']['scf.converged']['last'] != 1:
        raise AssertionError(f'{label}: unconverged SCF')
    history = profile['scf_history']
    if len(history) != counters['scf.iterations'] or not history[-1]['converged']:
        raise AssertionError(f'{label}: missing iteration history')
    step = 1
    for row in history:
        if row['step'] != step or not all(math.isfinite(row[k]) for k in ('energy', 'residual', 'elapsed_s')):
            raise AssertionError(f'{label}: bad SCF history entry')
        step = 1 if row['converged'] else step+1
    if sum(row['converged'] for row in history) != (6*n_atoms if source == 'numerical' else 1):
        raise AssertionError(f'{label}: unexpected cold SCF count')

    def count(counter):
        return counters.get(counter, 0)

    expected = dict(cold_displacements=0, response_columns=0, ordered_pairs=0,
                    **{'scf.iterations': by_name['scf.iteration']['calls']})
    if source == 'numerical':
        expected['cold_displacements'] = 6 * n_atoms
    if source in ('analytic', 'response'):
        expected['response_columns'] = 3 * n_atoms
    if source == 'analytic':
        expected['ordered_pairs'] = 9 * n_atoms * n_atoms
        for name in ('explicit.total', 'explicit.moments_mixed', 'explicit.h0_acp_group',
                     'explicit.revd4', 'analytic.response_cross'):
            if by_name[name]['calls'] != expected['ordered_pairs']:
                raise AssertionError(f'{label}: incomplete pair section {name}')
    if source in ('analytic', 'response'):
        if by_name['response.cpks_total']['calls'] != expected['response_columns']:
            raise AssertionError(f'{label}: incomplete response timing')
    if source in ('gradient', 'numerical'):
        gradients = 1 if source == 'gradient' else 6*n_atoms
        for name in ('fixed.basis', 'fixed.moments_s_d_q', 'gradient.contraction'):
            if by_name[name]['calls'] != gradients:
                raise AssertionError(f'{label}: unexpected preparation or gradient count: {name}')
        if {'gradient.basis', 'gradient.moments_s_d_q'} & by_name.keys():
            raise AssertionError(f'{label}: redundant gradient preparation')
    if source != 'gradient' and by_name['modes.eigensolve']['calls'] != 1:
        raise AssertionError(f'{label}: expected one mode solve')
    for key, amount in expected.items():
        if count(key) != amount:
            raise AssertionError(f'{label}: counter {key}={count(key)}, expected {amount}')


def run_case(exe, name, source, repeats):
    n_atoms = len(CASES[name][1].splitlines())
    n = 3*n_atoms
    expected = None
    timings = [[], []]
    warmup = int(repeats > 1)
    for iteration in range(-warmup, repeats):
        for enabled in ((False, True) if iteration % 2 == 0 else (True, False)):
            code, result, profile, error, elapsed, output = invoke(exe, name, source, enabled)
            label = f'{name}/{source}/enabled={enabled}/{iteration + 1}'
            if code != 0 or error:
                raise AssertionError(f'{label}: exit {code}, JSON error {error}\n{output}')
            if enabled:
                validate_profile(profile, source, n_atoms, label)
            elif profile is not None:
                raise AssertionError(f'{label}: unexpected profile.json')
            observed = validate_result(result, label)
            if len(observed) != (n+1 if source == 'gradient' else n*n+4*n):
                raise AssertionError(f'{label}: incomplete numeric result')
            if expected is None:
                expected = observed
            if observed != expected:
                raise AssertionError(f'{label}: profiling changed result.dat values')
            if iteration >= 0:
                timings[enabled].append(elapsed)
    return [statistics.median(values) for values in timings]


def malformed_case(exe):
    with tempfile.TemporaryDirectory(prefix='oxtb-profile-malformed-') as tmp:
        work = Path(tmp)
        (work / 'input.xyz').write_text('not an xyz file\n')
        env = dict(os.environ, OMP_NUM_THREADS='1', OPENBLAS_NUM_THREADS='1',
                   MKL_NUM_THREADS='1', BLIS_NUM_THREADS='1', VECLIB_MAXIMUM_THREADS='1',
                   NUMEXPR_NUM_THREADS='1', HOME=tmp)
        proc = subprocess.run([str(exe), 'input.xyz', 'numerical', '0', 'on'], cwd=work,
                              env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True, timeout=60)
        if proc.returncode <= 0 or (work/'result.dat').exists():
            raise AssertionError('malformed XYZ did not fail cleanly')
        path = work / 'profile.json'
        if not path.is_file():
            raise AssertionError('malformed profiled run did not write profile.json')
        try:
            profile = json.loads(path.read_text())
        except ValueError as exc:
            raise AssertionError('malformed run wrote invalid profile.json') from exc
        if not isinstance(profile, dict) or profile.get('success') is not False:
            raise AssertionError('malformed run must write profile.json with success=false')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('exe', type=Path)
    parser.add_argument('--quick', action='store_true', help='run the water case only')
    parser.add_argument('--repeat-overhead', type=int, default=1, metavar='N',
                        help='paired off/on repetitions per case/source (default: 1)' )
    args = parser.parse_args()
    if args.repeat_overhead < 1:
        parser.error('--repeat-overhead must be positive')
    exe = args.exe.resolve()
    if not exe.is_file():
        parser.error(f'executable not found: {exe}')
    if not os.access(exe, os.X_OK):
        parser.error(f'executable is not executable: {exe}')

    names = ('H2O',) if args.quick else tuple(CASES)
    for name in names:
        for source in SOURCES:
            off, on = run_case(exe, name, source, args.repeat_overhead)
            if args.repeat_overhead > 1:
                print(f'{name} {source}: median off={off:.6f} s on={on:.6f} s '
                      f'delta={on/off-1:+.2%} ({args.repeat_overhead} pairs)', flush=True)
    malformed_case(exe)
    # Force a failure inside the displaced-point path, not just the XYZ reader.
    CASES['invalid-spin'] = (1, CASES['H2O'][1])
    code, result, profile, error, _, output = invoke(exe, 'invalid-spin', 'numerical', True)
    if (code <= 0 or result is not None or error or not profile or profile.get('success') is not False
            or profile['counters'].get('cold_displacements') != 1):
        raise AssertionError(f'invalid spin did not stop at the first displacement: {output}')
    print(f'profile acceptance passed: {len(names)} molecule(s), {len(SOURCES)} sources; malformed input rejected')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
