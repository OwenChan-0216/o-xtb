#!/usr/bin/env python3
"""CLI regressions for the native g-xTB analytic and response Hessians."""
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile

EXE = Path(sys.argv[1]).resolve()
WATER = '3\n\nO 0 0 0\nH .96 0 0\nH -.24 .93 0\n'
HCN = '3\n\nH 0 0 -1.04\nC 0 0 0\nN 0 0 1.15\n'
ENV = dict(os.environ, OMP_NUM_THREADS='1', OPENBLAS_NUM_THREADS='1')


def require(ok, detail):
    if not ok:
        raise ValueError(detail)


def run(root, name, xyz, args, control=None, expect_failure=False):
    work = root/name
    work.mkdir()
    (work/'input.xyz').write_text(xyz)
    if control is not None:
        (work/'input.inp').write_text(control+'\n$end\n')
        args = [*args, '--input', 'input.inp']
    env = dict(ENV, HOME=str(work), XTBPATH=str(work))
    result = subprocess.run([EXE, 'input.xyz', *args], cwd=work, env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, timeout=180)
    if expect_failure:
        require(result.returncode != 0 and '[ERROR]' in result.stdout,
                (name, result.returncode, result.stdout[-1200:]))
        require(not (work/'hessian').exists() and not (work/'vibspectrum').exists(),
                (name, 'failed task wrote a Hessian artifact'))
    else:
        require(result.returncode == 0 and 'TOTAL ENERGY' in result.stdout,
                (name, result.returncode, result.stdout[-1500:]))
        for source in ('analytic', 'response'):
            if source in args:
                require('g-xTB Hessian: '+source+'; reference accuracy' in result.stdout,
                        (name, 'requested curvature was not evaluated'))
    return work, result.stdout


def matrix(work, n):
    values = []
    for token in (work/'hessian').read_text().split():
        try:
            values.append(float(token))
        except ValueError:
            continue
    require(len(values) == n*n and all(math.isfinite(x) for x in values),
            (work, 'bad Hessian element count', len(values)))
    return values


def frequencies(work, n):
    values = []
    for line in (work/'vibspectrum').read_text().splitlines():
        fields = line.split()
        if fields and fields[0].isdigit():
            values.append(float(fields[-3]))
    require(len(values) == 3*n and all(math.isfinite(x) for x in values),
            (work, 'bad frequency count', values))
    return values


def compare(a, b, tol, label):
    require(len(a) == len(b), (label, len(a), len(b)))
    error = max(abs(x-y) for x, y in zip(a, b))
    require(error <= tol, (label, 'max difference', error, 'tolerance', tol))


def main(root):
    n = 3
    common = ['--gxtb', '--norestart']

    # The default numerical path remains the reference for native --hess and --lvib.
    numerical, _ = run(root, 'hess-numerical', WATER, [*common, '--hess'])
    h0 = matrix(numerical, 3*n)
    legacy, _ = run(root, 'hess-explicit', WATER, [*common, '--hess', '--hess-source', 'numerical'])
    compare(h0, matrix(legacy, 3*n), 0.0, 'default numerical --hess changed')
    vib_default, _ = run(root, 'vib-default', WATER, [*common, '--lvib'])
    f0 = frequencies(vib_default, n)
    vib_repeat, _ = run(root, 'vib-explicit', WATER, [*common, '--lvib', '--lvib-hessian', 'numerical'])
    compare(f0, frequencies(vib_repeat, n), 0.0, 'default numerical --lvib changed')

    # Resolve the O(step^2) error separately: analytic against a short-step
    # cold SCF, response against the matching 0.005-bohr stencil.
    tight, _ = run(root, 'vib-tight', WATER,
                   [*common, '--lvib', '--lvib-sccacc', '.0001', '--lvib-hess-step', '.001'])
    ht = matrix(tight, 3*n)
    for source in ('analytic', 'response'):
        work, _ = run(root, 'hess-'+source, WATER,
                      [*common, '--hess', '--hess-source', source])
        native = matrix(work, 3*n)
        compare(ht if source == 'analytic' else h0, native, 2e-6, '--hess '+source)
        ir = [float(line.split()[-2]) for line in (work/'vibspectrum').read_text().splitlines()
              if line.split() and line.split()[0] in ('7', '8', '9')]
        compare(ir, [99.73231, 18.99965, 29.99951], .01, 'native IR '+source)
        work, _ = run(root, 'lvib-'+source, WATER,
                      [*common, '--lvib', '--lvib-hessian', source])
        compare(f0[6:], frequencies(work, n)[6:], 0.1, '--lvib '+source)
        compare(native, matrix(work, 3*n), 1e-8, 'native vs suite '+source)

    # Existing task wrappers must select the same provider on the same geometry.
    ohess_num, _ = run(root, 'ohess-numerical', WATER,
                       [*common, '--ohess', '--hess-source', 'numerical'])
    ohess_ana, _ = run(root, 'ohess-analytic', WATER,
                       [*common, '--ohess', '--hess-source', 'analytic'])
    compare(frequencies(ohess_num, n)[6:], frequencies(ohess_ana, n)[6:], .1, '--ohess analytic')
    rfo, _ = run(root, 'lopt-rfo-analytic', WATER,
                 [*common, '--lopt', '--lopt-engine', 'rfo', '--lopt-hessian', 'analytic'])
    require((rfo/'xtbopt.xyz').is_file(), '--lopt RFO did not write xtbopt.xyz')

    run(root, 'scan', WATER, [*common, '--lscan', '--lscan-method', 'rfo', '--lscan-coord',
        'distance', '--lscan-atoms', '1,2', '--lscan-step', '.02', '--lscan-nstep', '2',
        '--lscan-hessian', 'response'])
    nh3 = '4\n\nN 0 0 .03\nH .94 0 0\nH -.47 .81406388 0\nH -.47 -.81406388 0\n'
    ts, _ = run(root, 'prfo', nh3, [*common, '--lts', '--method', 'prfo', '--lts-level',
                'tight', '--lts-hessian', 'analytic'])
    irc, _ = run(root, 'irc', (ts/'xtbts.xyz').read_text(), [*common, '--lirc', '--method',
                 'gs', '--lirc-level', 'tight', '--lirc-grad-tol', '.0002', '--lirc-max-steps',
                 '60', '--lirc-hessian', 'response'])
    require((irc/'irc_forward.xyz').read_bytes() != (irc/'irc_backward.xyz').read_bytes(),
            'identical IRC paths')
    _, report = run(root, 'hot', WATER, [*common, '--lvib', '--lvib-hessian', 'analytic',
                    '--etemp', '15000', '--acc', '.01', '--lvib-sccacc', '.0001'])
    require('reference accuracy   1.0000E-04' in report, 'task reference accuracy lost')
    _, report = run(root, 'nonstationary', WATER,
                    [*common, '--lvib', '--lvib-hessian', 'analytic', '--acc', '10'],
                    expect_failure=True)
    require('stationary SCF reference' in report, 'expected stationarity refusal')

    # The dedicated --hess-source selector belongs to native Hessian tasks,
    # not the distinct landscape TS/IRC Hessian-provider interfaces.
    run(root, 'ts-wrong-source-selector', HCN,
        [*common, '--lts', '--hess-source', 'analytic'], expect_failure=True)
    run(root, 'irc-wrong-source-selector', HCN,
        [*common, '--lirc', '--hess-source', 'response'], expect_failure=True)

    # Invalid calculator/task/source combinations and unsafe execution modes fail loudly.
    run(root, 'non-gxtb', WATER, ['--hess', '--hess-source', 'analytic'], expect_failure=True)
    run(root, 'wrong-task', WATER, [*common, '--sp', '--hess-source', 'analytic'], expect_failure=True)
    run(root, 'bad-source', WATER, [*common, '--hess', '--hess-source', 'bogus'], expect_failure=True)
    for i, args in enumerate((['--hess', '--hess-source'],
                              ['--hess', '--hess-source', 'response', '--hess-source', 'analytic'],
                              ['--ohess', '--hess-source', 'analytic', '--lvib-hessian', 'response'])):
        run(root, 'conflict-'+str(i), WATER, [*common, *args], expect_failure=True)
    run(root, 'parallel-hess', WATER,
        [*common, '--lvib', '--lvib-hessian', 'response', '--lvib-hess-jobs', '2'],
        expect_failure=True)
    run(root, 'fixed-atoms', WATER,
        [*common, '--hess', '--hess-source', 'analytic'], '$fix\n atoms: 1',
        expect_failure=True)
    run(root, 'unconverged-scf', WATER,
        [*common, '--hess', '--hess-source', 'analytic'], '$scc\n maxiterations=1',
        expect_failure=True)


with tempfile.TemporaryDirectory() as temporary:
    main(Path(temporary))
