#!/usr/bin/env python3
"""Linux cold resource and thread study. Each invocation measures one method/build/axis."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
from statistics import median
import sys
import tempfile

from benchmark import ROOT, METHODS
from bench_environment import environment
from bench_observe import observe, compare_observations
from bench_resources import run_measured
from bench_scaling import WATER_SIZES, water_cluster, fit_scaling
from bench_threads import available_cpus, matrix, thread_env as controls, readback
from test_gfn_profile import validate as validate_gfn
from test_profile import validate_profile


METRICS = ('elapsed_ms', 'root_ms', 'peak_rss_kib', 'tree_rss_kib', 'peak_threads', 'peak_processes')


def thread_env(cfg):
    env = controls(cfg)
    for key in ('MKL_NUM_THREADS', 'BLIS_NUM_THREADS', 'GOTO_NUM_THREADS'):
        env[key] = str(cfg['blas'])
    env.update(OMP_DYNAMIC='FALSE', MKL_DYNAMIC='FALSE')
    return env


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build', type=Path, required=True, help='one build directory, not an install prefix')
    parser.add_argument('--method', choices=METHODS, default='gfn2')
    parser.add_argument('--axis', choices=('scale','omp','blas','wait','limit','workers'), required=True)
    parser.add_argument('--source', choices=('gradient','numerical','response','analytic'), default='gradient',
                        help='g-xTB scale probe only; worker sweeps always use numerical --lvib')
    parser.add_argument('--copies', nargs='+', type=int, help='water copies, scale only')
    parser.add_argument('--input', type=Path, help='neutral singlet XYZ for non-scale sweeps')
    parser.add_argument('--budget', type=int, help='fixed CPU affinity width (default: all allowed)')
    parser.add_argument('--counts', type=int, nargs='+', help='explicit thread/worker levels')
    parser.add_argument('--runs', type=int, default=3)
    parser.add_argument('--warmup', type=int, default=1)
    parser.add_argument('--timeout', type=float, default=120)
    parser.add_argument('--interval-ms', type=float, default=5)
    parser.add_argument('--output', type=Path, required=True, help='new result directory')
    a = parser.parse_args(argv)
    if not sys.platform.startswith('linux') or not hasattr(os, 'pidfd_open'):
        parser.error('Linux process accounting and CPU affinity required')
    cpus = sorted(available_cpus())
    budget = len(cpus) if a.budget is None else a.budget
    if not 1 <= budget <= len(cpus):
        parser.error('budget exceeds available CPUs or is not positive')
    a.cpus = cpus[:budget]
    if a.runs < 1 or a.warmup < 0 or not all(math.isfinite(x) and x > 0 for x in (a.timeout, a.interval_ms)):
        parser.error('invalid run count, warmup, timeout or sampling interval')
    if a.source != 'gradient' and (a.method != 'gxtb' or a.axis != 'scale'):
        parser.error('--source requires --axis scale --method gxtb')
    if a.axis == 'scale':
        if a.input or a.counts:
            parser.error('scale uses --copies rather than --input or --counts')
        if not a.copies:
            a.copies = [1,2,4] if a.method == 'gxtb' else [1,4,16,32]
        if len(set(a.copies)) != len(a.copies) or any(n not in WATER_SIZES for n in a.copies):
            parser.error(f'expected unique sizes from {WATER_SIZES}')
        a.configs = [dict(matrix('omp',[1],budget)[0], axis='scale', level=n) for n in sorted(a.copies)]
        exe = 'oxtb-profile' if a.method == 'gxtb' else 'oxtb-gfn-profile'
    else:
        if a.copies:
            parser.error('--copies is only for scale')
        counts = a.counts or [x for x in (1,2,4,8) if x <= budget]
        if len(set(counts)) != len(counts) or any(n < 1 or n > budget for n in counts):
            parser.error('expected unique positive levels within the CPU budget')
        if a.axis in ('omp','blas','workers') and 1 not in counts:
            parser.error('include a one-thread control')
        a.configs = matrix(a.axis, sorted(counts), budget)
        exe = 'oxtb'
        if a.axis=='wait' and a.counts:
            parser.error('wait uses the fixed budget, not --counts')
        if not a.input:
            small = a.axis == 'workers' or a.method == 'gxtb'
            a.input = ROOT/('bench/inputs/water.xyz' if small else 'assets/inputs/xyz/taxol.xyz')
        if a.input.suffix != '.xyz' or not a.input.is_file():
            parser.error('expected an existing XYZ file')
    a.exe = (a.build/exe).resolve()
    if not a.exe.is_file() or not os.access(a.exe,os.X_OK):
        parser.error(f'build the {exe} target first: {a.exe}')
    return a


def check_dimensions(counters, n, method, source):
    """Require measured extents; validate against the independent water-family shape."""
    expected = {'atoms': n}
    if method != 'gfnff':
        for key in ('nao', 'nshell'):
            if type(counters.get(key)) is not int or counters[key] <= 0:
                raise ValueError(f'invalid {key}')
        matrix_bytes = 8 * counters['nao']**2
        expected.update(spin_channels=1, electrons=8*(n//3), density_bytes=matrix_bytes,
                        coeff_bytes=matrix_bytes)
        if method == 'gxtb':
            expected['fock_bytes'] = matrix_bytes
    if source == 'gradient':
        expected.update(gradient_calls=1, gradient_bytes=24*n)
    else:
        expected.update(hessian_calls=1, hessian_bytes=72*n*n, selected_dipole_bytes=72*n)
        if source == 'numerical':
            expected['gradient_calls'] = 6*n
    for key, value in expected.items():
        if type(counters.get(key)) is not int or counters[key] != value:
            raise ValueError(f'{key}: expected {value}, got {counters.get(key)}')


def collect(a, cfg, raw, work, row):
    (work/'input.xyz').write_bytes(raw)
    n = int(raw.splitlines()[0])
    row.update(n_atoms=n, input_sha256=hashlib.sha256(raw).hexdigest())
    cmd = [str(a.exe), 'input.xyz']
    if a.axis == 'scale':
        cmd += [a.source if a.method=='gxtb' else a.method, '0', 'on']
    else:
        task = 'vib' if a.axis == 'workers' else 'grad'
        args = ['--lvib','--lvib-hessian','numerical','--lvib-hess-jobs',str(cfg['workers'])] if task=='vib' else ['--grad']
        if cfg['limit'] is not None:
            args += ['--blas-threads',str(cfg['limit'])]
        cmd += [*METHODS[a.method], *args, '--norestart','--ljson']
    env = dict(os.environ, **thread_env(cfg), HOME=str(work), XTBHOME=str(work), XTBPATH=str(ROOT))
    row['argv'] = cmd
    row['thread_controls'] = thread_env(cfg)
    row.update(run_measured(cmd,work,env,a.timeout,a.interval_ms))
    log = (work/'console.log').read_text(errors='replace')
    row['readback'] = readback(log,cfg)
    if row['returncode'] != 0 or row['timed_out']:
        raise ValueError('timeout' if row['timed_out'] else f"exit {row['returncode']}")
    if a.axis == 'scale':
        p = json.loads((work/'profile.json').read_text())
        if a.method == 'gxtb':
            validate_profile(p,a.source,n,'scale')
        else:
            validate_gfn(p,a.method)
        row['root_ms'] = next(s['inclusive_s'] for s in p['sections'] if s['name']=='total')*1000
        row['counters'] = p['counters']
        check_dimensions(p['counters'], n, a.method, a.source)
        data = (work/'result.dat').read_bytes()
        values = list(map(float,data.split()))
        expected = 1+3*n if a.source=='gradient' else 9*n*n+12*n
        if len(values)!=expected or not all(map(math.isfinite,values)):
            raise ValueError('invalid numerical stream')
        row['result_sha256'] = hashlib.sha256(data).hexdigest()
        if a.source=='gradient':
            row['energy'] = values[0]
        return
    observed = observe(work,dict(task=task,method=a.method,args=args,n_atoms=n))
    if observed['n_atoms'] != n:
        raise ValueError('input and result atom counts disagree')
    row['observations'] = observed
    if task=='vib' and observed.get('n_eval') != 6*n+1:
        raise ValueError('incomplete numerical Hessian')
    for key, expected in [('omp',cfg['omp']),('blas',cfg['limit'] or cfg['blas']),('workers',cfg['workers'])]:
        actual = row['readback'].get(key+'_readback')
        if actual is not None and actual != expected:
            raise ValueError(f'{key} readback {actual} differs from {expected}')
    if a.axis in ('omp','wait') and row['readback'].get('omp_readback') is None:
        raise ValueError('OMP team not confirmed')
    if a.axis=='workers' and cfg['workers']>1 and row['readback'].get('workers_readback') is None:
        raise ValueError('worker pool not confirmed')
    if a.axis=='limit' and row['readback'].get('blas_readback') is None:
        raise ValueError('runtime BLAS limit not verified')


def summarize(rows, configs, runs, warmup):
    summary = []
    for cfg in configs:
        group = [r for r in rows if r['config']==cfg]
        m = [r for r in group if r['phase']=='measure']
        complete = len(m)==runs and len(group)==runs+warmup and all(r['ok'] for r in group)
        item = dict(config=cfg,n_atoms=group[0].get('n_atoms'),complete=complete,median={},mad={})
        if complete:
            for key in METRICS:
                values = [r.get(key) for r in m]
                if None not in values:
                    center = median(values)
                    item['median'][key] = center
                    item['mad'][key] = median(abs(v-center) for v in values)
            item['counters'] = m[0].get('counters')
            item['readback'] = m[0]['readback']
        summary.append(item)
    return summary


def run(a):
    a.output.mkdir(parents=True,exist_ok=False)
    fixed = a.input.read_bytes() if a.input else None
    binaries = {a.exe.name: a.exe}
    if a.axis == 'scale' and (a.build/'oxtb').is_file():
        binaries['oxtb'] = a.build/'oxtb'
    info = environment(ROOT, binaries, {**os.environ, **thread_env(a.configs[0])})
    info.update(method=a.method,axis=a.axis,cpus=a.cpus,runs=a.runs,warmup=a.warmup,
                interval_ms=a.interval_ms,timeout_s=a.timeout,configs=a.configs,
                source=a.source if a.axis=='scale' else ('numerical' if a.axis=='workers' else 'gradient'),
                environments=[thread_env(c) for c in a.configs],input=str(a.input) if a.input else 'water_cluster')
    (a.output/'environment.json').write_text(json.dumps(info,indent=2)+'\n')
    rows, refs = [], {}
    with (a.output/'samples.jsonl').open('w') as stream:
        for rnd in range(-a.warmup,a.runs):
            for cfg in (a.configs if rnd<0 or rnd%2==0 else reversed(a.configs)):
                row = dict(config=cfg,phase='measure' if rnd>=0 else 'warmup',round=rnd,ok=False)
                with tempfile.TemporaryDirectory(prefix='oxtb-study-') as tmp:
                    work = Path(tmp)
                    try:
                        raw = fixed if fixed is not None else water_cluster(cfg['level']).encode()
                        collect(a,cfg,raw,work,row)
                        ref = refs.setdefault(row['input_sha256'],row)
                        if a.axis=='scale':
                            if row['result_sha256'] != ref['result_sha256'] or row['counters'] != ref['counters']:
                                raise ValueError('result or work counts changed')
                        else:
                            drift = compare_observations(ref['observations'], row['observations'])
                            if drift:
                                raise ValueError('; '.join(drift[:4]))
                        row['ok'] = True
                    except (OSError, ValueError, TypeError, AssertionError, KeyError, IndexError, ArithmeticError) as exc:
                        row['error'] = str(exc)
                        if (work/'console.log').exists():
                            row['log'] = f'failure-{len(rows)}.log'
                            (a.output/row['log']).write_bytes((work/'console.log').read_bytes())
                        print(cfg['level'],exc,file=sys.stderr)
                    rows.append(row)
                    stream.write(json.dumps(row,allow_nan=False)+'\n')
                    stream.flush()
    summary = summarize(rows,a.configs,a.runs,a.warmup)
    ok = all(s['complete'] for s in summary)
    fits = {}
    if a.axis=='scale' and ok and a.runs > 1:
        for key in METRICS[:4]:
            if all(key in s['median'] and s['median'][key]>0 for s in summary):
                points = {s['n_atoms']:[r[key] for r in rows if r['n_atoms']==s['n_atoms'] and r['phase']=='measure'] for s in summary}
                fits[key] = fit_scaling(points)
    if a.axis != 'scale' and ok and a.runs > 1:
        base = summary[0]['median']['elapsed_ms']
        for item in summary:
            item['relative_to_first'] = base / item['median']['elapsed_ms']
    result = dict(success=ok,summary=summary,fits=fits)
    (a.output/'summary.json').write_text(json.dumps(result,indent=2,allow_nan=False)+'\n')
    for s in summary:
        print(s['config']['level'],s['median'] if s['complete'] else 'FAILED')
    return 0 if ok else 1


def main(argv=None):
    a = parse_args(argv)
    old = os.sched_getaffinity(0)
    try:
        os.sched_setaffinity(0,a.cpus)
        return run(a)
    finally:
        os.sched_setaffinity(0,old)


if __name__=='__main__':
    try:
        sys.exit(main())
    except (ValueError,OSError) as exc:
        sys.exit(f'resource study: {exc}')
