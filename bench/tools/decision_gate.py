#!/usr/bin/env python3
"""Prospective paired screening, not a scientific certification or a CI speed test."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import subprocess
import sys

from benchmark import ROOT, THREADS, load_cases, sample
from bench_environment import environment
import bench_resources
from gate_performance import assess
from gate_science import check_science

ROLES = ('baseline', 'candidate')


def select(plan):
    required = {'objective', 'targets', 'runs', 'warmup', 'minimum_pct', 'memory_limit_pct', 'risk'}
    if not isinstance(plan, dict) or set(plan) != required:
        raise ValueError(f'expected exactly {sorted(required)}')
    if not isinstance(plan['objective'], str) or not plan['objective'].strip():
        raise ValueError('register a concrete objective')
    if plan['risk'] not in ('low', 'complex'):
        raise ValueError('risk must be low or complex')
    for key, lower in [('warmup', 1), ('runs', 5)]:
        if type(plan[key]) is not int or plan[key] < lower:
            raise ValueError(f'{key} must be an integer >= {lower}')
    for key, lower in [('minimum_pct', 3 if plan['risk']=='low' else 10), ('memory_limit_pct', 0)]:
        v = plan[key]
        if type(v) not in (int, float) or not lower <= v < 100:
            raise ValueError(f'{key} must be in [{lower}, 100)')
    cases = {c['id']: c for c in load_cases('extended') if 'reject' not in c}
    ids = plan['targets']
    if not isinstance(ids, list) or not ids or not all(isinstance(i,str) and i in cases for i in ids):
        raise ValueError('use positive manifest case IDs only')
    if len(set(ids)) != len(ids):
        raise ValueError('duplicate target')
    return [cases[i] for i in ids]


def trial(out, case, role, exe, env, phase, index, timeout):
    metrics = {}

    def measure(cmd, work, local, seconds):
        # A Python launcher can impose a floor on wait4 high-water accounting.
        # Refuse to interpret a reading inside that floor as a memory pass.
        # Keep manifests, observations and report memory out of the launcher.
        # Helper startup is outside the timed interval; the helper still uses
        # exactly the C-D wait4/pidfd monitor and an explicit floor check.
        helper = subprocess.run([sys.executable, '-I', '-S', bench_resources.__file__,
                                 str(seconds), *cmd], cwd=work, env=local,
                                capture_output=True, text=True)
        if helper.returncode:
            raise OSError(f'resource monitor failed: {helper.stderr[-500:]}')
        metrics.update(json.loads(helper.stdout))
        return metrics['returncode'], metrics['elapsed_ms'], work/'console.log'

    row = sample(out, case, role, exe, env, phase, index, timeout, runner=measure)
    row['resources'] = metrics
    return row


def usable_peak(row):
    data = row['resources']
    peak = data.get('peak_rss_kib')
    if not peak or peak <= data['launcher_peak_kib'] or data.get('peak_processes') != 1:
        return None
    return peak


def decide(plan, cases, rows, identical):
    runs, warmup = plan['runs'], plan['warmup']
    by_id = {case['id']: [] for case in cases}
    for row in rows:
        by_id[row['id']].append(row)
    errors = {}
    for case in cases:
        key = case['id']
        issues = check_science(case, by_id[key], runs, warmup)
        if issues:
            errors[key] = issues
    if errors:
        return dict(verdict='blocked', science_errors=errors, performance={})
    reports = {}
    for key, group in by_id.items():
        measured = {(r['round'],r['role']): r for r in group if r['phase']=='measure'}
        pairs = []
        for i in range(1, runs+1):
            a, b = (measured[i, role] for role in ROLES)
            pairs.append((a['elapsed_ms'], b['elapsed_ms'], usable_peak(a), usable_peak(b)))
        reports[key] = assess(pairs, plan['risk'], plan['minimum_pct'], plan['memory_limit_pct'])
    outcomes = {r['verdict'] for r in reports.values()}
    if 'incomplete' in outcomes:
        verdict = 'incomplete'
    elif identical or outcomes != {'review'}:
        verdict = 'retain'
    else:
        verdict = 'review'
    return dict(verdict=verdict, identical_binary=identical, performance=reports,
                note='Manual scientific evidence is required before adoption; review is not approval.')


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('plan','baseline','candidate','output'):
        parser.add_argument('--'+name, required=True, type=Path)
    parser.add_argument('--timeout', type=float, default=180)
    args = parser.parse_args(argv)
    if not sys.platform.startswith('linux') or not hasattr(os,'pidfd_open'):
        parser.error('Linux with pidfd_open required')
    if not math.isfinite(args.timeout) or args.timeout <= 0:
        parser.error('expected finite positive timeout')
    raw = args.plan.read_bytes()
    plan = json.loads(raw)
    cases = select(plan)
    binaries = {role: getattr(args, role).resolve(strict=True) for role in ROLES}
    env = dict(os.environ, **THREADS, XTBPATH=str(ROOT))
    info = environment(ROOT, binaries, env)
    hashes = {r: info['binaries'][r]['sha256'] for r in ROLES}
    if not all(hashes.values()):
        raise ValueError('unidentified executable')
    info.update(plan_sha256=hashlib.sha256(raw).hexdigest(), cases=cases, timeout=args.timeout)
    out = args.output
    out.mkdir(parents=True, exist_ok=False)
    (out/'plan.json').write_bytes(raw)
    (out/'environment.json').write_text(json.dumps(info, indent=2)+'\n')
    rows = []
    with (out/'samples.jsonl').open('x') as stream:
        for phase, count in [('warmup',plan['warmup']), ('measure',plan['runs'])]:
            for i in range(count):
                for case in cases:
                    for role in (ROLES if i%2 == 0 else ROLES[::-1]):
                        row = trial(out, case, role, binaries[role], env, phase, i+1, args.timeout)
                        rows.append(row)
                        stream.write(json.dumps(row,allow_nan=False)+'\n')
                        stream.flush()
    for role, path in binaries.items():
        if hashlib.sha256(path.read_bytes()).hexdigest() != hashes[role]:
            raise ValueError(f'{role} executable changed during study')
    result = decide(plan, cases, rows, len(set(hashes.values())) == 1)
    (out/'decision.json').write_text(json.dumps(result,allow_nan=False,indent=2)+'\n')
    print(result['verdict'], out/'decision.json')
    return int(result['verdict'] in ('blocked','incomplete'))


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (OSError,ValueError) as error:
        sys.exit(str(error))
