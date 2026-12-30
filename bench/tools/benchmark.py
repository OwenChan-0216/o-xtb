#!/usr/bin/env python3
"""Cold-process oxtb benchmarks: fixed workloads, isolated runs and paired comparisons."""
import argparse
from datetime import datetime, timezone
import hashlib
import itertools
import json
import math
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time

from bench_environment import environment
from bench_observe import observe
from bench_report import write_reports

ROOT = Path(__file__).resolve().parents[2]
SUITES = ('quick', 'standard', 'extended')
METHODS = {'gfn'+n: ['--gfn', n] for n in ('ff', '0', '1', '2')}
METHODS['gxtb'] = ['--gxtb']
THREADS = dict(OMP_NUM_THREADS='1', OPENBLAS_NUM_THREADS='1', MKL_NUM_THREADS='1',
               BLIS_NUM_THREADS='1', OMP_DYNAMIC='FALSE', MKL_DYNAMIC='FALSE')


def input_bytes(root, case, key):
    """Return the exact bytes sent to the calculator, including optional grids."""
    path = root/case[key]
    data = path.read_bytes()
    if path.suffix != '.xyz':
        if 'grid' in case:
            raise ValueError('grid expansion requires XYZ')
        return data
    lines = data.decode('utf-8').rstrip().splitlines()
    if len(lines) < 3 or int(lines[0]) != len(lines)-2:
        raise ValueError(f'{path}: invalid XYZ atom count')
    if 'grid' not in case:
        return data
    n = case['grid']
    if type(n) is not int or not 2 <= n <= 8 or 'product' in case:
        raise ValueError('expected a single XYZ input and grid side 2..8')
    atoms = [line.split() for line in lines[2:]]
    output = [str(len(atoms)*n**3), f'{n}^3 copies of {path.name}, 4 angstrom spacing']
    for cell in itertools.product(range(n), repeat=3):
        for symbol, x, y, z in atoms:
            coords = [f'{float(a)+4*i:.8f}' for a, i in zip((x,y,z), cell)]
            output.append(' '.join([symbol, *coords]))
    return ('\n'.join(output)+'\n').encode('ascii')


def load_cases(suite, root=ROOT):
    cases = []
    seen = set()
    for level in SUITES[:SUITES.index(suite)+1]:
        manifest = root/'bench'/'manifests'/(level+'.json')
        entries = json.loads(manifest.read_text(encoding='utf-8'))
        if not isinstance(entries, list) or not entries:
            raise ValueError(f'{manifest}: expected a nonempty array')
        for case in entries:
            required = {'id', 'method', 'task', 'input', 'args'}
            if (not isinstance(case, dict) or not required <= case.keys()
                    or case.keys() - required - {'product', 'reject', 'grid'}):
                raise ValueError(f'{manifest}: wrong fields in {case!r}')
            name = case['id']
            if not isinstance(name, str) or not re.fullmatch('[a-zA-Z0-9][a-zA-Z0-9_.-]*', name) or name in seen:
                raise ValueError(f'duplicate or invalid case ID: {name!r}')
            seen.add(name)
            if not isinstance(case['method'], str) or case['method'] not in METHODS or case['task'] not in ('sp','grad','opt','scan','vib','hess','ts','irc'):
                raise ValueError(f'{name}: invalid method or task')
            if 'reject' in case and (not isinstance(case['reject'], str) or not case['reject'].strip()):
                raise ValueError(f'{name}: empty rejection diagnostic')
            args = case['args']
            reserved = {'--gfn', '--gfn0', '--gfn1', '--gfn2', '--gfnff', '--gxtb', '--lts-product',
                        '--restart', '--norestart', '--ljson', '--parallel', '-P', '--blas-threads'}
            if not isinstance(args, list) or not args or any(not isinstance(a, str) or not a or a in reserved for a in args):
                raise ValueError(f'{name}: invalid or driver-owned argument')
            if 'product' in case and case['task'] != 'ts':
                raise ValueError(f'{name}: product requires a band task')
            if any(a.lower().endswith(('-restart', '-hess-jobs')) or a.lower() in
                   {'--namespace', '--json', '--input', '-i', '--gfn-ff', '--tblite'} for a in args):
                raise ValueError(f'{name}: invalid execution override')
            hashes = {}
            n_atoms = None
            for key in ('input', 'product'):
                if key not in case:
                    continue
                if not isinstance(case[key], str) or not case[key]:
                    raise ValueError(f'{name}: expected a file name')
                path = Path(case[key])
                if path.is_absolute() or root not in (root/path).resolve().parents:
                    raise ValueError(f'{name}: input outside repository')
                data = input_bytes(root, case, key)
                hashes[key] = hashlib.sha256(data).hexdigest()
                if path.suffix == '.xyz':
                    count = int(data.splitlines()[0])
                    if n_atoms is not None and count != n_atoms:
                        raise ValueError(f'{name}: inconsistent endpoint sizes')
                    n_atoms = count
            cases.append(dict(case, level=level, sha256=hashes, n_atoms=n_atoms))
    return cases


def execute(cmd, work, env, timeout):
    # With no pipes, communicate(timeout=...) polls waitpid with exponential
    # sleeps on POSIX, quantizing short SPs to e.g. 31 or 63 ms. Wait for EOF.
    start = time.perf_counter_ns()
    proc = subprocess.Popen(cmd, cwd=work, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            stdin=subprocess.DEVNULL, start_new_session=os.name == 'posix')
    try:
        output, _ = proc.communicate(timeout=timeout)
        code = proc.returncode
    except (subprocess.TimeoutExpired, KeyboardInterrupt) as exc:
        if os.name == 'posix':
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        else:
            proc.kill()
        output, _ = proc.communicate()
        if isinstance(exc, KeyboardInterrupt):
            raise
        code = None
    elapsed = (time.perf_counter_ns()-start)/1e6
    log = work/'console.log'
    log.write_bytes(output)
    return code, elapsed, log


def sample(out, case, role, exe, env, phase, index, timeout, *, runner=None):
    record = dict(id=case['id'], role=role, phase=phase, round=index, elapsed_ms=None,
                  returncode=None, status='failed', message='', observations={})
    with tempfile.TemporaryDirectory(prefix='oxtb-bench-') as tmp:
        work = Path(tmp)
        inputs = {}
        for key, expected in case['sha256'].items():
            source = ROOT/case[key]
            target = work/(key+source.suffix)
            data = input_bytes(ROOT, case, key)
            if hashlib.sha256(data).hexdigest() != expected:
                raise ValueError(f'input changed during run: {source}')
            target.write_bytes(data)
            inputs[key] = target.name
        cmd = [str(exe), inputs['input'], *METHODS[case['method']], *case['args'], '--norestart', '--ljson']
        if 'product' in inputs:
            cmd.extend(['--lts-product', inputs['product']])
        record['argv'] = cmd
        local = dict(env, HOME=tmp, USERPROFILE=tmp, XDG_CONFIG_HOME=tmp, XTBHOME=tmp)
        try:
            code, ms, log = (runner or execute)(cmd, work, local, timeout)
        except OSError as exc:
            record['message'] = str(exc)
            return record
        record.update(returncode=code, elapsed_ms=ms)
        if code is None:
            record.update(status='timeout', message=f'timeout after {timeout:g} s')
        elif 'reject' in case:
            text = log.read_text(encoding='utf-8', errors='replace')
            if (0 < code < 128 and '[ERROR]' in text and case['reject'] in text
                    and not any(work.glob('landscape_*.json'))):
                record.update(status='rejected', message=case['reject'])
            else:
                record['message'] = f"expected clean refusal containing {case['reject']!r}, got exit {code}"
        elif code != 0:
            record['message'] = f'exit {code}'
        else:
            try:
                observed = observe(work, case)
                json.dumps(observed, allow_nan=False)
                record.update(status='ok', observations=observed)
            except (ValueError, KeyError, TypeError, OSError, IndexError, ArithmeticError) as exc:
                record['message'] = f'invalid result: {exc}'
        if record['status'] in ('failed', 'timeout'):
            rel = Path('failures')/f"{case['id']}-{role}-{phase}-{index}.log"
            (out/rel).parent.mkdir(exist_ok=True)
            (out/rel).write_bytes(log.read_bytes())
            record['log'] = str(rel)
    return record


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--suite', choices=SUITES, default='quick')
    parser.add_argument('--list', action='store_true', help='validate manifests and list selected cases')
    parser.add_argument('--only', action='append', metavar='ID', help='exact case ID; repeat to include more')
    parser.add_argument('--exe', type=Path, help='single executable')
    parser.add_argument('--baseline', type=Path)
    parser.add_argument('--candidate', type=Path)
    parser.add_argument('--runs', type=int, default=5)
    parser.add_argument('--warmup', type=int, default=1)
    parser.add_argument('--timeout', type=float, default=180, help='seconds per process')
    parser.add_argument('--output', type=Path, help='new directory (default: bench/results/<UTC timestamp>)')
    args = parser.parse_args(argv)
    if args.runs < 1 or args.warmup < 0 or not math.isfinite(args.timeout) or args.timeout <= 0:
        parser.error('require runs >= 1, warmup >= 0, finite positive timeout')
    cases = load_cases(args.suite)
    if args.only:
        unknown = set(args.only)-{case['id'] for case in cases}
        if unknown:
            parser.error('unknown ID in this suite: '+', '.join(sorted(unknown)))
        cases = [case for case in cases if case['id'] in args.only]
    if args.list:
        for c in cases:
            print(c['level'], c['id'], c['method'], c['task'], c['input'], 'reject' if 'reject' in c else 'run')
        return 0
    if args.exe and not (args.baseline or args.candidate):
        binaries = {'candidate': args.exe.resolve()}
    elif args.baseline and args.candidate and not args.exe:
        binaries = {'baseline': args.baseline.resolve(), 'candidate': args.candidate.resolve()}
    else:
        parser.error('specify --exe or both --baseline and --candidate')
    for path in binaries.values():
        if not path.is_file() or not os.access(path, os.X_OK):
            parser.error(f'not an executable: {path}')
    out = args.output or ROOT/'bench'/'results'/datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%S.%fZ')
    out.mkdir(parents=True, exist_ok=False)
    env = dict(os.environ, **THREADS, XTBPATH=str(ROOT))
    metadata = environment(ROOT, binaries, env)
    metadata['benchmark'] = dict(suite=args.suite, cases=cases, runs=args.runs, warmup=args.warmup,
                                 timeout=args.timeout, threads=THREADS, xtbpath=str(ROOT),
                                 utc=datetime.now(timezone.utc).isoformat())
    (out/'environment.json').write_text(json.dumps(metadata, indent=2, allow_nan=False)+'\n', encoding='utf-8')
    roles = list(binaries)
    samples = []
    with (out/'samples.jsonl').open('w', encoding='utf-8') as stream:
        for case in cases:
            print(case['id'], flush=True)
            for phase, count in [('warmup', args.warmup), ('measure', args.runs)]:
                for i in range(count):
                    for role in (roles if i%2 == 0 else reversed(roles)):
                        row = sample(out, case, role, binaries[role], env, phase, i+1, args.timeout)
                        stream.write(json.dumps(row, allow_nan=False)+'\n')
                        stream.flush()
                        samples.append(row)
    ok = write_reports(out, cases, roles, samples, args.runs, args.warmup)
    print(out/'report.md')
    return 0 if ok else 1


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (OSError, ValueError) as exc:
        sys.exit(f'benchmark: {exc}')
