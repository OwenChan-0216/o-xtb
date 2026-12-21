// Offline reference exporter for g-xTB 2.0.1, axtb 296b286. Atomic units.
use axtb::Molecule;
use axtb_gxtb::{cn::*, eeqbc::*, model::Model, Conventions, data::v2_0_1::*, repulsion};
fn sample(z: &[usize], xyz: &[[f64;3]], charge: f64) {
    let model = Model::v2_0_1(Conventions::Gxtb);
    let mol = Molecule::new(z, xyz, charge, None).unwrap();
    let cn = gxtb_cn(&model,&mol);
    let b = basis_cn(&model,&mol);
    let e = eeqbc_charges(&model,&mol).unwrap();
    let w: Vec<_> = (1..=z.len()).map(|i| i as f64).collect();
    let mut grad = vec![[0.;3];z.len()];
    eeqbc_charge_gradient(&model,&mol,&w,&mut grad).unwrap();
    gxtb_cn_gradient(&model,&mol,&w,&mut grad);
    basis_cn_gradient(&model,&mol,&w,&mut grad);
    println!("{} {} {:.17e}",z.len(),charge,z.iter().map(|a| INCREMENT[a-1]).sum::<f64>());
    for (i,&a) in z.iter().enumerate() {
        let f = (cn[i]+1e-12).sqrt()-1e-6;
        let s = [repulsion::alpha(a,cn[i]).0,1.+IPEA_CN[a-1]*f,1.+HUBBARD_CN[a-1]*f,1.+AES_DIP_SCALE[a-1]*f];
        print!("{a}");
        for v in xyz[i].iter().chain([cn[i],b[i],e.cn[i],e.qloc[i],e.charges[i]].iter()).chain(&s).chain(&grad[i]) {
            print!(" {v:.17e}");
        }
        println!();
    }
}
fn main() {
    sample(&[1,8,58], &[[0.21,-1.43,0.37],[1.08,0.27,-0.04],[-1.4,2.01,0.82]],0.);
    sample(&[8,1,1,17], &[[0.,0.,0.],[1.8,0.,0.],[-0.4,1.7,0.],[35.,0.,0.]],-1.);
    sample(&[2], &[[0.;3]],1.);
    for r in [24.999999,25.,25.000001] { sample(&[87,55], &[[0.;3],[r,0.,0.]],1.); }
    for a in 1..=103 { sample(&[a,8,1], &[[0.;3],[3.1,0.27,0.5],[1.4,-1.7,0.3]],1.); }
    println!("0 0 0");
}
