# SPDX-License-Identifier: LGPL-3.0-or-later
"""Native g-xTB PES acceptance: isolated cold jobs, no external reference binary."""
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile

EXE = Path(sys.argv[1]).resolve()
WATER = '3\n\nO 0 0 0\nH .96 0 0\nH -.24 .93 0\n'
FRH = '2\n\nFr 0 0 -1.165\nH 0 0 1.165\n'


def ammonia(height):
    return (f'4\n\nN 0 0 {height}\nH .94 0 0\n'
            'H -.47 .81406388 0\nH -.47 -.81406388 0\n')


def require(condition, detail):
    if not condition:
        raise ValueError(detail)


def job(root, name, xyz, args, task, failure=None, control=None):
    work = root/name
    work.mkdir()
    (work/'input.xyz').write_text(xyz)
    (work/'product.xyz').write_text(ammonia(-.38))
    (work/'xtbrestart').write_bytes(b'poison')
    if control:
        (work/'input.inp').write_text(control+'\n$end\n')
        args += ' --input input.inp'
    env = dict(os.environ, OMP_NUM_THREADS='1', OPENBLAS_NUM_THREADS='1',
               HOME=str(work), XTBPATH=str(work))
    cmd = [EXE, 'input.xyz', '--gxtb', '--ljson', *args.split()]
    r = subprocess.run(cmd, env=env, cwd=work, stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, text=True, timeout=120)
    require((work/'xtbrestart').read_bytes() == b'poison', name+' restart written')
    require('GFN2-xTB' not in r.stdout, name+' wrong calculator')
    path = work/f'landscape_{task}.json'
    if failure:
        require(r.returncode > 0 and failure in r.stdout and 'TOTAL ENERGY' not in r.stdout,
                (name, r.returncode, r.stdout[-1500:]))
        require(not (work/'hessian').exists(), name+' wrote a failed Hessian')
        if path.exists():
            require(not json.loads(path.read_text())['converged'], name+' false success')
        return
    require(r.returncode == 0 and r.stdout.count('TOTAL ENERGY') == 1, (name,r.stdout[-1800:]))
    doc = json.loads(path.read_text())
    # A completed vibration analysis with an imaginary mode has format-2
    # status 'incomplete' (not a minimum), even for an intentional TS.
    status = 1 if task=='vib' and name.startswith('saddle') else 0
    require(doc['converged'] and doc['status']==status and doc['task']==task, (name,doc))
    require(doc['provenance']['method']=='g-xTB 2.0.1', (name,doc['provenance']))
    total = next(line for line in r.stdout.splitlines() if 'TOTAL ENERGY' in line)
    require(abs(float(total.split('TOTAL ENERGY')[1].split()[0])-doc['energy'])<1e-9, (name,total,doc['energy']))
    if '--lvib-restart pin' in args:
        require(r.stdout.count('g-xTB: pinned central SCF') == 1, (name, r.stdout[-1200:]))
        require(doc['counters']['n_eval'] == 6*doc['n_atoms']+2, doc)
    print(name,doc['energy'])
    return work,doc


def matrix(work,n):
    a = [float(x) for x in (work/'hessian').read_text().split() if not x.startswith('$')]
    require(len(a)==n*n and all(map(math.isfinite,a)),work)
    require(max(abs(a[i*n+j]-a[j*n+i]) for i in range(n) for j in range(n)) < 1e-9, work)
    return a


def spectrum(work,n):
    lines = (work/'vibspectrum').read_text().splitlines()
    freq = [float(l.split()[-3]) for l in lines if l.split() and l.split()[0].isdigit()]
    require(len(freq)==3*n and all(map(math.isfinite,freq)),work)
    require(max(map(abs,freq[:6]))<0.1,work)
    return freq[6:]


def modes(work,n):
    # G98 provides Cartesian displacement columns at two decimal places.
    lines = (work/'g98.out').read_text().splitlines()
    vectors = []
    for i,line in enumerate(lines):
        if line.strip().startswith('Atom AN'):
            rows = [list(map(float,x.split()[2:])) for x in lines[i+1:i+1+n]]
            for k in range(0,len(rows[0]),3):
                v = [x for row in rows for x in row[k:k+3]]
                length = math.sqrt(sum(x*x for x in v))
                vectors.append([x/length for x in v])
    require(len(vectors)==3*n-6,work)
    return vectors


def compare_vibrations(root,key,xyz,expected):
    n = int(xyz.splitlines()[0])
    native,_ = job(root,key+'native',xyz,'--hess --acc .0001','hess')
    h0 = matrix(native,3*n)
    f0 = spectrum(native,n)
    require(sum(x < -10 for x in f0)==expected,(key,f0))
    if not expected:
        require(all(abs(x-y)<1 for x,y in zip(f0,[1602.87,3617.02,3673.27])),f0)
    for step,acc in [('.005','.0001'),('.01','.0001'),('.0025','.0001'),('.005','.01')]:
        path,d = job(root,key+step+acc,xyz,
                     f'--lvib --lvib-hess-step {step} --lvib-sccacc {acc} --acc {acc}','vib')
        require(d['counters']['n_imag']==expected and d['counters']['n_eval']==6*n+1,d['counters'])
        f = spectrum(path,n)
        require(max(abs(x-y) for x,y in zip(f0,f))<=1,(key,f0,f))
        if (step,acc)==('.005','.0001'):
            require(max(abs(x-y) for x,y in zip(h0,matrix(path,3*n)))<1e-8,key+' Hessian')
            # Compare mode directions up to sign, allowing mixing within
            # the two near-degenerate NH3 pairs.
            v = modes(path,n)
            for i,u in enumerate(modes(native,n)):
                overlap = sum(sum(a*b for a,b in zip(u,w))**2 for j,w in enumerate(v)
                              if abs(f[j]-f0[i])<1)
                require(overlap>0.98,(key,i,overlap))


def optimization(root):
    p,d = job(root,'chain',WATER,'--ohess tight','vib')
    opt = json.loads((p/'landscape_opt.json').read_text())
    require(opt['converged'] and opt['provenance']['method']=='g-xTB 2.0.1',opt)
    require(abs(d['energy']+76.437641572)<1e-8 and abs(d['energy']-opt['energy'])<1e-10,d)
    minimum = (p/'xtbopt.xyz').read_text()
    compare_vibrations(root,'water',minimum,0)
    p,d = job(root,'rfo',WATER,'--lopt --lopt-engine rfo --lopt-level tight','opt')
    require(abs(d['energy']-opt['energy'])<1e-7,d)
    p,d = job(root,'fixed',WATER,'--opt','opt',control='$fix\n atoms: 1')
    require(max(map(abs,d['geometry']['coordinates'][0]))<1e-12,d)
    scan = '--lscan --lscan-coord distance --lscan-atoms 1,2 --lscan-step .02 --lscan-nstep 3'
    for mode in ('relaxed','rigid'):
        p,d = job(root,mode,WATER,scan+(' --lscan-mode rigid' if mode=='rigid' else ''),'scan')
        c,h = d['counters'],d['history']
        require(d['flags']['bidirectional'] and c['n_forward']==4 and c['n_valid']==7,c)
        require(h['reached'][3]>h['reached'][0]+.05 and abs(h['reached'][-1]-h['reached'][0])<.001,h)
        require(max(abs(a-b) for a,b in zip(h['energy'],reversed(h['energy'])))<1e-6,h)
        require(len((p/'xtbscan.log').read_text().splitlines())==35,p)
    _,d = job(root,'grid',WATER,scan.replace('nstep 3','nstep 2')+
              ' --lscan-ndim 2 --lscan-coord2 distance --lscan-atoms2 1,3 --lscan-step2 .02 --lscan-nstep2 2','scan')
    require(d['counters']['n_valid']==9,d['counters'])


def reaction(root):
    p,d = job(root,'saddle',ammonia(.03),'--lts --method prfo --lts-level tight','ts')
    require(d['counters']['n_imag']==1 and d['values']['gnorm']<1e-5,d)
    require(abs(d['energy']+56.54188775)<1e-7 and abs(d['values']['imag_freq']+998.7)<1,d)
    ts = (p/'xtbts.xyz').read_text()
    compare_vibrations(root,'saddle',ts,1)
    band,b = job(root,'cineb',ammonia(.38),'--lts --method cineb --lts-product product.xyz --lts-images 5','ts')
    require(b['flags']['is_saddle'] and b['counters']['n_imag']==1 and (band/'path.xyz').exists(),b)
    require(abs(b['energy']-d['energy'])<1e-6,b)
    p,r = job(root,'irc',ts,'--lirc --method gs --lirc-level tight --lirc-grad-tol .0002 --lirc-max-steps 60','irc')
    require(abs(r['energy']-d['energy'])<1e-8 and r['counters']['n_scf_fail']==0,r)
    heights = []
    for direction,side in [('forward','fwd'),('backward','bwd')]:
        require(r['flags']['reached_min_'+side] and r['counters']['n_'+side]>5,r['flags'])
        end = (p/f'irc_{direction}.xyz').read_text().splitlines()[-6:]
        z = [float(l.split()[-1]) for l in end[2:]]
        heights.append(z[0]-sum(z[1:])/3)
        e = r['values']['e_min_'+side]
        require(abs(e+56.551881194)<1e-7 and e<r['energy'],e)
        # Recompute each endpoint independently; equal energies alone cannot
        # distinguish the two symmetry-related pyramids.
        _,v = job(root,direction,'\n'.join(end)+'\n','--lvib --lvib-sccacc .0001','vib')
        require(v['counters']['n_imag']==0 and abs(v['energy']-e)<1e-6,v)
    require(heights[0]*heights[1]<-.09,heights)


def guards(root):
    # Check the default and alternative calculators independently of --gxtb.
    for method, name in [('0','GFN0-xTB'), ('1','GFN1-xTB'), ('2','GFN2-xTB'), ('ff','GFN-FF')]:
        work = root/method
        work.mkdir()
        (work/'water.xyz').write_text(WATER)
        subprocess.run([EXE,'water.xyz','--gfn',method,'--sp','--ljson','--norestart'],
                       cwd=work, check=True, capture_output=True, timeout=45,
                       env=dict(os.environ, HOME=str(work), XTBPATH=str(work),
                                OMP_NUM_THREADS='1', OPENBLAS_NUM_THREADS='1'))
        doc = json.loads((work/'landscape_sp.json').read_text())
        require(doc['provenance']['method']==name, doc['provenance'])
    cold, _ = job(root,'fd_cold',WATER,'--lvib --lvib-sccacc 1e-7','vib')
    pin, _ = job(root,'fd_pin',WATER,'--lvib --lvib-sccacc 1e-7 --lvib-restart pin','vib')
    require(max(abs(x-y) for x,y in zip(matrix(cold,9), matrix(pin,9))) <= 1e-8, 'pin Hessian')
    require(spectrum(cold,3) == spectrum(pin,3), 'pin frequencies')
    for i,extra in enumerate(['', '--lvib-sccacc 1e-7 --lvib-hess-jobs 2', '--lvib-hessian file']):
        job(root,'reject_pin'+str(i),WATER,'--lvib --lvib-restart pin '+extra,'vib','requires serial numerical FD')
    job(root,'high',FRH,'--lvib','vib')
    job(root,'high_model',FRH,'--lvib --lvib-hessian model','vib','D2 model Hessian')
    for task,flag in [('opt','lopt'),('scan','lscan'),('ts','lts'),('irc','lirc'),('vib','lvib')]:
        job(root,flag,WATER,f'--{flag} --{flag}-restart warm',task,'only cold SCF')
    for task,args in [('hess','--hess'),('vib','--lvib --lvib-sccacc .0001')]:
        job(root,'failed'+task,WATER,args+' --acc .0001',task,'SCF iteration limit',
            '$scc\n maxiterations=11')
    job(root,'budget',WATER,'--lopt --lopt-max-steps 1','opt','did not converge')
    radical='2\n\nO 0 0 0\nH .98 0 0\n'
    _,d = job(root,'radical',radical,'--lopt --etemp 5000','opt')
    require(d['provenance']['spin']==1 and d['values']['etemp']==5000,d)


with tempfile.TemporaryDirectory() as folder:
    {'opt':optimization,'reaction':reaction,'guards':guards}[sys.argv[2]](Path(folder))
