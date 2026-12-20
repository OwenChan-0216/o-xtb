// Offline fixture exporter only. Not compiled or invoked by o-xtb.
// Use axtb and axtb-gxtb from the same checkout as the P1 parameter source.
use axtb::Molecule;
use axtb_gxtb::{basis::{integrals, Basis}, model::Model, Conventions};

fn main() {
    let model = Model::v2_0_1(Conventions::Gxtb);
    let xyz = [[0.21, -1.43, 0.37], [1.08, 0.27, -0.04], [-1.4, 2.01, 0.82]];
    let q = [0.12, -0.43, 0.31];
    let mol = Molecule::new(&[1, 8, 58], &xyz, 0.0, Some(1)).unwrap();
    let basis = Basis::new(&model, &mol, &q).unwrap();
    let cutoff = basis.pair_cutoff(&model);
    let (s, d, quad) = integrals(&mol, &basis.scf, cutoff, false);
    let (h, _, _) = integrals(&mol, &basis.h0, cutoff, false);
    println!("{} {} {:.16e}", mol.nat(), basis.scf.nao, cutoff);
    for i in 0..mol.nat() {
        println!("{} {} {} {} {} {:.16e} {:.16e} {:.16e}", mol.numbers[i], xyz[i][0], xyz[i][1],
                 xyz[i][2], q[i], basis.cn[i], basis.qeff[i], basis.qeff_h0[i]);
    }
    for i in 0..s.len() {
        print!("{:.16e} {:.16e}",s[i],h[i]);
        for a in d.iter().chain(quad.iter()) { print!(" {:.16e}",a[i]); }
        println!();
    }
}
