# SPDX-License-Identifier: LGPL-3.0-or-later
"""Cold molecular CLI contract, including official energies and gradients."""
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile

EXE = Path(sys.argv[1]).resolve()
CASES = json.loads((Path(__file__).resolve().parents[1] / 'inputs/gxtb/reference.json').read_text())


def invoke(work, *args, fail=False):
    env = dict(os.environ, HOME=str(work), XTBPATH=str(work), OMP_NUM_THREADS='1', OPENBLAS_NUM_THREADS='1')
    r = subprocess.run([EXE, 'input.xyz', *args], cwd=work, env=env, stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, text=True, timeout=45)
    if fail:
        if r.returncode <= 0 or 'TOTAL ENERGY' in r.stdout or '[ERROR]' not in r.stdout:
            raise ValueError((args, r.returncode, r.stdout[-800:]))
    elif r.returncode or r.stdout.count('TOTAL ENERGY') != 1 or 'native Fortran, cold SCF' not in r.stdout:
        raise ValueError((args, r.returncode, r.stdout[-800:]))
    if 'GFN2-xTB' in r.stdout or (work/'xtbrestart').read_bytes() != b'not a wavefunction':
        raise ValueError('native backend or restart contamination')
    return r.stdout


def setup(work, case):
    rows = case['xyz_angstrom']
    (work/'input.xyz').write_text(f'{len(rows)}\n\n'+'\n'.join(rows)+'\n')
    (work/'xtbrestart').write_bytes(b'not a wavefunction')
    (work/'param_gfn2-xtb.txt').write_text('unusable GFN2 parameters\n')
    (work/'.xtbrc').write_text('$scc\n maxiterations=1\n$end\n')


def gradient(work):
    lines = (work/'gradient').read_text().splitlines()
    n = int((work/'input.xyz').read_text().splitlines()[0])
    return [float(t) for row in lines[2+n:2+2*n] for t in row.split()]


def check(case):
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        setup(work, case)
        for task in ('sp','grad'):
            invoke(work, '--'+task, '--chrg', str(case['charge']), '--uhf', str(case['uhf']),
                   '--acc', '0.01', '--gxtb', '--ljson')
            result = json.loads((work/f'landscape_{task}.json').read_text())
            provenance = result['provenance']
            if not (result['converged'] and result['task']==task and result['status']==0
                    and provenance['method']=='g-xTB 2.0.1' and provenance['spin']==case['uhf']
                    and provenance['charge']==case['charge'] and result['values']['etemp']==0
                    and result['values']['accuracy']==0.01 and result['counters']['scf_iterations']>0
                    and abs(result['energy']-case['energy_Eh'])<=1e-8):
                raise ValueError((case['name'],result))
            if task=='sp':
                if (work/'gradient').exists():
                    raise ValueError('SP wrote a gradient')
                continue
            g = gradient(work)
            ref = sum(case['gradient_Eh_per_bohr'], [])
            if len(g)!=len(ref) or not all(abs(x-y)<=1e-7 for x,y in zip(g,ref)):
                raise ValueError((case['name'],g,ref))
            if not math.isclose(math.sqrt(sum(x*x for x in g)),result['values']['gnorm'],abs_tol=1e-10):
                raise ValueError('inconsistent gradient norm')
            if not (work/'input.engrad').is_file():
                raise ValueError('missing ORCA gradient')


for case in CASES:
    check(case)
with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    cases = {c['name']: c for c in CASES}
    setup(work,cases['water'])
    for bad in ('--gfn 0','--gfn2','--gfnff','--tblite','--alpb water','--md','--opt --method ancopt','--ohess --method fire',
                '--lopt-restart pin','--lopt-restart warm','--restart','--json','--molden','--gxtb',
                '--uhf 1','--uhf -1','--chrg 0:1','--chrg 0 -c 1','--acc nan','--etemp -1',
                '--chrg 0,1','--acc 1,2','--etemp /'):
        invoke(work,'--gxtb',*bad.split(),fail=True)
        invoke(work,*bad.split(),'--gxtb',fail=True)
    for control in ('$gfn\n method=1','$constrain\n atoms: 1','$scc\n maxiterations=1','$fix\n atoms: 99'):
        (work/'ctl').write_text(control+'\n$end\n')
        invoke(work,'--gxtb','--grad','--ljson','-I','ctl',fail=True)
    if (work/'gradient').exists() or (work/'landscape_grad.json').exists():
        raise ValueError('success artifacts on failure')
    (work/'ctl').write_text('$fix\n atoms: 1\n$end\n')
    invoke(work,'--gxtb','--grad','-I','ctl')
    if gradient(work)[:3]!=[0]*3 or not any(gradient(work)[3:]):
        raise ValueError('fixed gradient projection')
    setup(work,cases['OH'])
    invoke(work,'--gxtb','--ljson','--norestart')
    if json.loads((work/'landscape_sp.json').read_text())['provenance']['spin']!=1:
        raise ValueError('automatic spin')
    (work/'input.xyz').write_text('2\n\nH 0 0 0\nH 3 0 0\n')
    invoke(work,'--gxtb','--ljson','--etemp','5000','--acc','0.0001')
    hot = json.loads((work/'landscape_sp.json').read_text())
    invoke(work,'--gxtb','--ljson','--acc','0.0001')
    cold = json.loads((work/'landscape_sp.json').read_text())
    if hot['values']['etemp']!=5000 or not abs(hot['energy']-cold['energy'])>1e-5:
        raise ValueError('electronic temperature ignored')

    # Isolated alkalis: rounded spin count one, fractional reference count
    # just below one. Official 2.0.1, --grad --uhf 1 --acc .0001, 0 K.
    for atom, energy in [('Li', -7.471859903404), ('Na', -162.257768101806),
                         ('K', -599.883379063364), ('Rb', -24.029012575960),
                         ('Cs', -20.063233597274), ('Fr', -19.065554332228)]:
        (work/'input.xyz').write_text(f'1\n\n{atom} 0 0 0\n')
        invoke(work,'--gxtb','--grad','--ljson','--acc','.0001')
        doc = json.loads((work/'landscape_grad.json').read_text())
        if doc['provenance']['spin'] != 1 or not abs(doc['energy']-energy) < 1e-8:
            raise ValueError((atom,doc))
        invoke(work,'--gxtb','--uhf','3',fail=True)
