"""Positive C-A cases: verify the run contract before looking at speed."""
import math
from pathlib import Path

from benchmark import METHODS, ROOT, input_bytes
from bench_observe import _METHODS, _TASKS, compare_observations

_REQUIRED = {
    'sp': ('gnorm',),
    'opt': ('gnorm', 'xtbopt.xyz_fingerprint', 'n_eval', 'n_steps'),
    'grad': ('gnorm',),
    'hess': ('gnorm', 'hessian_fingerprint', 'vibspectrum_fingerprint', 'frequency_count'),
    'vib': ('gnorm', 'hessian_fingerprint', 'vibspectrum_fingerprint',
            'vib_normal_modes_fingerprint', 'frequency_count', 'n_imag', 'n_eval'),
    'scan': ('n_points', 'n_valid', 'xtbscan.log_fingerprint'),
    'ts': ('n_imag', 'imag_freq', 'xtbts.xyz_fingerprint', 'n_eval'),
    'irc': ('n_fwd', 'n_bwd', 'e_min_fwd', 'e_min_bwd', 'energy_ts',
            'irc_forward.xyz_fingerprint', 'irc_backward.xyz_fingerprint'),
}


def _number(x):
    return type(x) in (float, int) and math.isfinite(x)


def check_science(case, rows, runs, warmup):
    """Return diagnostics for one loaded manifest case (including warmups)."""
    if 'reject' in case or case.get('task') not in _REQUIRED or case.get('method') not in METHODS:
        return ['only positive manifest cases are supported']
    if type(runs) is not int or runs < 1 or type(warmup) is not int or warmup < 0:
        return ['invalid round counts']
    task, method, args = case['task'], case['method'], case['args']
    argv = ['input'+Path(case['input']).suffix, *METHODS[method], *args, '--norestart', '--ljson']
    required = {'energy', 'geometry_fingerprint', *_REQUIRED[task]}
    if 'product' in case:
        argv.extend(['--lts-product', 'product'+Path(case['product']).suffix])
        required.add('path.xyz_fingerprint')
    n = case['n_atoms']
    if n is None:
        # The only non-XYZ manifest inputs are plain Turbomole $coord blocks.
        lines = input_bytes(ROOT, case, 'input').decode().splitlines()
        if not lines or lines[0].strip() != '$coord':
            return ['cannot establish input atom count']
        n = 0
        for line in lines[1:]:
            if line.strip().startswith('$'):
                break
            if line.strip():
                n += 1
    if task == 'grad':
        required.update(f'gradient_{i}' for i in range(3*n))
    state = dict(n_atoms=n, method_code=list(_METHODS).index(method)+1,
                 task_code=_TASKS[task])
    for flag, name in [('--chrg','charge'), ('--uhf','spin')]:
        state[name] = int(args[args.index(flag)+1]) if flag in args else 0
    remaining = {(role, phase, i) for role in ('baseline', 'candidate')
                 for phase, count in [('warmup', warmup), ('measure', runs)]
                 for i in range(1, count+1)}
    errors = []
    reference = None
    for row in rows:
        key = row.get('role'), row.get('phase'), row.get('round')
        if type(key[2]) is not int or key not in remaining or row.get('id') != case['id']:
            errors.append(f'unexpected or duplicate sample: {key}')
            continue
        remaining.remove(key)
        if row.get('returncode') != 0 or row.get('status') != 'ok':
            errors.append(f'{key}: expected successful exit: {row.get("message")}')
        if not _number(row.get('elapsed_ms')) or row['elapsed_ms'] <= 0:
            errors.append(f'{key}: invalid timing')
        if row.get('argv', [])[1:] != argv:
            errors.append(f'{key}: invocation differs from manifest')
        obs = row.get('observations')
        if not isinstance(obs, dict) or not all(map(_number, obs.values())):
            errors.append(f'{key}: invalid observations')
            continue
        missing = required.difference(obs)
        if missing:
            errors.append(f'{key}: missing {task} observables {sorted(missing)}')
            continue
        if any(obs.get(k) != v for k, v in state.items()):
            errors.append(f'{key}: method, task, charge, spin or atom count differs')
        if task == 'scan' and not (obs['n_points'] == obs['n_valid'] > 0):
            errors.append(f'{key}: incomplete scan')
        if task == 'ts' and (obs['n_imag'] != 1 or obs['imag_freq'] >= 0):
            errors.append(f'{key}: not a first-order saddle')
        if task == 'irc' and min(obs['n_fwd'], obs['n_bwd']) <= 0:
            errors.append(f'{key}: incomplete IRC')
        if reference is None:
            reference = obs
        differences = compare_observations(reference, obs)
        if differences:
            errors.append(f'{key}: scientific drift: ' + '; '.join(differences[:4]))
    if remaining:
        errors.append(f'missing rounds: {sorted(remaining)}')
    return errors
