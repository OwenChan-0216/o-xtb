"""Reporting for the C-A cold-process driver. No timing threshold is a gate."""
import csv
import json
import math
from statistics import median

from bench_observe import compare_observations


def summarize(case, records, runs, warmup):
    """Require a complete set of round IDs, including successful warmups."""
    reject = case.get('reject')
    expected = 'rejected' if reject else 'ok'
    times, errors, observations = [], [], {}
    for phase, count in [('warmup', warmup), ('measure', runs)]:
        rows = [row for row in records if row['phase'] == phase]
        if sorted(row['round'] for row in rows) != list(range(1, count+1)):
            errors.append(f'missing or duplicate {phase} round')
        for row in rows:
            key = (phase, row['round'])
            label = f'{phase} {key[1]}'
            if row['status'] != expected or (reject and reject not in row['message']):
                errors.append(f"{label}: expected {expected}, got {row['status']}: {row['message']}")
                continue
            if reject:
                continue
            value = row['elapsed_ms']
            if not isinstance(value, (int, float)) or not math.isfinite(value) or value <= 0:
                errors.append(f'{label}: invalid elapsed time')
                continue
            if phase == 'measure':
                times.append(value)
            observations[key] = row['observations']
    if observations:
        first = next(iter(observations.values()))
        for key, obs in observations.items():
            drift = compare_observations(first, obs)
            if drift:
                errors.append(f'{key}: repeatability: '+ '; '.join(drift[:4]))
    center = median(times) if times and not errors else None
    return dict(status='failed' if errors else expected, count=len(times), median_ms=center,
                mad_ms=median(abs(t-center) for t in times) if center is not None else None), observations, errors


def write_reports(out, cases, roles, samples, runs, warmup):
    """Emit per-role timing statistics and only scientifically comparable ratios."""
    groups = {(case['id'], role): [] for case in cases for role in roles}
    for sample in samples:
        groups[sample['id'], sample['role']].append(sample)
    paired = len(roles) == 2
    results, csv_rows, diagnostics = [], [], []
    lines = ['# Benchmark report', '', f'Measurements: {runs}; warmups: {warmup} per role.', '',
             'Times are median ± MAD (ms). Ratio = baseline / candidate; >1 is faster.', '']
    if runs == 1:
        lines += ['Smoke run only; no speedups reported.', '']
    lines += ['| Case | '+' | '.join(roles)+' | Comparison |', '|---|'+'---:|'*len(roles)+'---|']
    for case in cases:
        info = {k: case[k] for k in ('id', 'method', 'task')}
        cid = case['id']
        stats, obs, errors, cells = {}, {}, [], []
        for role in roles:
            data, obs[role], issues = summarize(case, groups[cid, role], runs, warmup)
            stats[role] = data
            errors.extend(f'{role}: {issue}' for issue in issues)
            csv_rows.append(dict(info, role=role, **data))
            cells.append(data['status'] if data['median_ms'] is None else
                         "{median_ms:.3f} ± {mad_ms:.3f}".format(**data))
        if paired and not errors and 'reject' not in case:
            for key, reference in obs['baseline'].items():
                diff = compare_observations(reference, obs['candidate'][key])
                if diff:
                    errors.append(f'{key}: baseline/candidate drift: '+ '; '.join(diff[:4]))
        ratio = None
        if errors:
            reason = 'failed checks'
        elif 'reject' in case:
            reason = 'expected rejection'
        elif not paired:
            reason = 'single binary'
        elif runs < 2:
            reason = 'smoke only'
        else:
            ratio = stats['baseline']['median_ms']/stats['candidate']['median_ms']
            reason = 'complete and comparable'
        comparison = dict(eligible=ratio is not None, speedup=ratio, reason=reason)
        results.append(dict(info, roles=stats, comparison=comparison, diagnostics=errors))
        diagnostics.extend(f'{cid}: {error}' for error in errors)
        lines.append('| '+' | '.join([cid, *cells, f'{ratio:.3f}×' if ratio else reason])+' |')
    if diagnostics:
        lines += ['', '## Diagnostics', ''] + ['- '+msg for msg in diagnostics]
    payload = dict(schema_version=1, runs=runs, warmup=warmup, roles=roles,
                   all_ok=not diagnostics, cases=results, diagnostics=diagnostics)
    (out/'comparison.json').write_text(json.dumps(payload, indent=2, allow_nan=False)+'\n', encoding='utf-8')
    (out/'report.md').write_text('\n'.join(lines)+'\n', encoding='utf-8')
    with (out/'summary.csv').open('w', newline='', encoding='utf-8') as stream:
        writer = csv.DictWriter(stream, fieldnames=list(csv_rows[0]))
        writer.writeheader()
        writer.writerows(csv_rows)
    return not diagnostics
