#!/usr/bin/env python3
"""Maintainer check: compare compiled Rust and Fortran constants, not printed decimals.

Usage: python3 src/gxtb/tools/verify.py ../../rust/axtb /path/to/build/include
Uses rustc on the four standalone upstream data files, not Cargo or the generator.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
# All values are written as 8-byte words, including integer indices.
RUST = '''
use std::io::{self,Write};
trait Dump { fn dump(&self, dst: &mut Vec<u8>); }
impl Dump for f64 { fn dump(&self,dst:&mut Vec<u8>){dst.extend(self.to_ne_bytes())} }
impl Dump for usize { fn dump(&self,dst:&mut Vec<u8>){dst.extend((*self as i64).to_ne_bytes())} }
impl Dump for u8 { fn dump(&self,dst:&mut Vec<u8>){(*self as usize).dump(dst)} }
impl<T:Dump> Dump for [T] { fn dump(&self,dst:&mut Vec<u8>){for v in self {v.dump(dst)}} }
impl<T:Dump,const N:usize> Dump for [T;N] { fn dump(&self,dst:&mut Vec<u8>){self[..].dump(dst)} }
fn main(){
 let mut out=Vec::new();
 let mut first_shell=vec![1usize];let mut first_primitive=vec![1usize];
 let mut angular=Vec::new();let mut qv_weights=Vec::new();
 let (mut alpha,mut c0,mut c1)=(Vec::<f64>::new(),Vec::<f64>::new(),Vec::<f64>::new());
 for z in 1..=103 {
    let element=basis_data::ELEMENTS[z].as_ref().unwrap();qv_weights.push(element.k);
    for sh in &element.shells[..v201::NSHELL[z-1]] {
       angular.push(sh.l);alpha.extend(sh.alpha);c0.extend(sh.c0);c1.extend(sh.c1);
       first_primitive.push(alpha.len()+1);
    }
    first_shell.push(angular.len()+1);
 }
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('axtb', type=Path)
    parser.add_argument('include', type=Path)
    args = parser.parse_args()
    paths = {'v201': 'gxtb/src/data/v2_0_1.rs', 'basis_data': 'gxtb/src/data/qvszp.rs',
             'shared': 'gxtb/src/data/v1_1.rs', 'd4_data': 'd4/src/data.rs'}
    rust, fort, labels = [], ['program dump', 'use iso_fortran_env, only: int64'], []
    for mod, src in paths.items():
        path = args.axtb.resolve() / 'crates' / src
        rust.append(f'#[path={json.dumps(str(path))}] mod {mod};')
        fort.append('use xtb_gxtb_' + mod)
    # d4/src/data.rs re-exports two base constants; resolve their original definitions.
    elements = args.axtb.resolve() / 'crates/base/src/elements.rs'
    rust.extend(['extern crate self as axtb_base;', f'#[path={json.dumps(str(elements))}] pub mod elements;', RUST])
    fort += ['implicit none', 'integer :: u', "open(newunit=u,file='values',form='unformatted',access='stream')"]
    for mod in paths:
        text = (HERE.parent / (mod + '.f90')).read_text()
        for kind, key, dims in re.findall(r'(integer|real\(wp\)), parameter, public :: (\w+)\(([\d,]+)\)', text):
            symbol = key if mod == 'basis_data' else mod + '::' + key.upper()
            rust.append(symbol + '.dump(&mut out);')
            fort.append('write(u) ' + (f'int({key},int64)' if kind == 'integer' else key))
            count = 1
            for dim in dims.split(','):
                count *= int(dim)
            labels.append((key, count))
    rust.append('io::stdout().write_all(&out).unwrap();}')
    fort.extend(['close(u)', 'end program'])
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        (work / 'dump.rs').write_text('\n'.join(rust))
        (work / 'dump.f90').write_text('\n'.join(fort))
        subprocess.run(['rustc', '--edition=2021', '-Adead_code', '-Aunused_imports', 'dump.rs', '-o', 'reference'], cwd=work, check=True)
        subprocess.run(['gfortran', '-I' + str(args.include.resolve()), 'dump.f90', args.include.resolve().parent / 'liboxtb.a', '-o', 'actual'], cwd=work, check=True)
        reference = subprocess.check_output([work/'reference'])
        subprocess.run([work/'actual'], cwd=work, check=True)
        actual = (work/'values').read_bytes()
    idx = 0
    for key, count in labels:
        end = idx + 8*count
        if reference[idx:end] != actual[idx:end]:
            raise SystemExit('compiled value mismatch: ' + key)
        idx = end
    if (len(labels), idx, len(reference), len(actual)) != (81, 59810*8, 59810*8, 59810*8):
        raise SystemExit('incomplete export')
    print(f'{len(labels)} tables, {idx//8} identical words, native SHA256 {hashlib.sha256(actual).hexdigest()}')


if __name__ == '__main__':
    main()
