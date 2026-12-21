// Offline fixed-density oracle. Run as an axtb-gxtb example at 296b286.
use axtb::Molecule;
use axtb_gxtb::{
    basis::{integrals, Basis},
    cn::gxtb_cn,
    coulomb::*,
    data::v2_0_1::REF_OCC,
    eeqbc::eeqbc_charges,
    exchange::Exchange,
    fock::shell_list,
    h0::*,
    model::Model,
    mulliken::moments_by_rows,
    repulsion::Repulsion,
    revd4::RevD4,
    Conventions,
};
use faer::Par;
fn sample(z: &[usize], xyz: &[[f64; 3]], charge: f64, open: bool) {
    let model = Model::v2_0_1(Conventions::Gxtb);
    let mol = Molecule::new(z, xyz, charge, None).unwrap();
    let cn = gxtb_cn(&model, &mol);
    let basis = Basis::new(&model, &mol, &eeqbc_charges(&model, &mol).unwrap().charges).unwrap();
    let b = &basis.scf;
    let n = b.nao;
    let cut = basis.pair_cutoff(&model);
    let (s, d, q) = integrals(&mol, b, cut, false);
    let sh = shell_list(b);
    let iso = IsotropicCache::new(&model, &mol, &sh, &cn);
    let aes = AesCache::new(&model, &mol, &cn);
    let rep = Repulsion::new(&model, &mol, &cn);
    let disp = RevD4::new(&model, &mol).unwrap();
    let atm = disp.three_body(&model, &mol, None).0;
    let ex = Exchange::new(&model, &mol, &sh, &b.ao2sh, false);
    // Remove only the +K/2 bond-order part of the dense PS contraction.
    // The difference isolates bond order without changing onsite exchange.
    let mut pure = ex.clone();
    for (k, g) in pure.k1.iter_mut().zip(&ex.gx) {
        *k = -0.125 * g;
    }
    let mut h = build_h0(&model, &mol, &basis.h0, &cn, cut, false);
    let mut ha = vec![0.; n * n];
    let mut hp = ha.clone();
    add_anisotropy(n, &b.ao2at, &d, &anisotropy(&model, &mol), &mut ha);
    add_acp(
        &mol,
        b,
        &AcpSet::new(&model, &mol, &cn, cut),
        &mut hp,
        Par::Seq,
        false,
    );
    for i in 0..n {
        for j in 0..i {
            h[j * n + i] = h[i * n + j];
            hp[j * n + i] = hp[i * n + j];
        }
    }
    let mut p = vec![0.; n * n];
    let mut m = p.clone();
    for i in 0..n {
        for j in 0..n {
            let (a, k) = (i.min(j) + 1, i.max(j) + 1);
            p[i * n + j] = if i == j {
                REF_OCC[z[b.ao2at[i]] - 1][sh[b.ao2sh[i]].1] / (2 * sh[b.ao2sh[i]].2 + 1) as f64
            } else {
                0.
            } + ((a * 13 + k * 7) % 17) as f64 * 0.003
                - 0.022;
            if open {
                m[i * n + j] = ((a * 7 + k * 3) % 11) as f64 * 0.002 - 0.009;
            }
        }
    }
    let energy = |p: &[f64], m: &[f64]| {
        let (pop, dip, qp) = moments_by_rows(b, &s, &d, &q, p, false);
        let mag = axtb_gxtb::mulliken::shell_populations(b, &s, m, false);
        let qs: Vec<_> = sh
            .iter()
            .zip(pop)
            .map(|(&(a, k, _), x)| REF_OCC[z[a] - 1][k] - x)
            .collect();
        let qa = iso.atom_charges(&qs);
        let [e1, e2, e3, e4] = iso.energies(&qs, false);
        let dot = |v: &[f64]| v.iter().zip(p).map(|(a, b)| a * b).sum::<f64>();
        let spin = if open {
            [1., -1.]
                .iter()
                .map(|w| p.iter().zip(m).map(|(a, b)| 0.5 * (a + w * b)).collect())
                .collect()
        } else {
            vec![p.to_vec()]
        };
        let pr = ex.products(&s, &spin, Par::Seq);
        let (x, _, _, _) = ex.evaluate_parts(&s, &spin, &pr, &qs, false, Par::Seq, false);
        let (bare, _, _, _) = pure.evaluate_parts(&s, &spin, &pr, &qs, false, Par::Seq, false);
        [
            e1,
            e2,
            e3,
            e4,
            rep.energy(&qa),
            aes.energy(&mol, &qa, &dip, &qp, false),
            spin_energy(&model, &mol, &sh, &mag),
            dot(&h),
            dot(&ha),
            dot(&hp),
            disp.two_body(&qa).0,
            atm,
            bare,
            x - bare,
            0.,
            0.,
        ]
    };
    println!("{} {} {} {}", z.len(), charge, n, open as usize);
    for (a, r) in z.iter().zip(xyz) {
        println!("{a} {} {} {}", r[0], r[1], r[2]);
    }
    for x in &energy(&p, &m)[..14] {
        print!(" {x:.17e}");
    }
    println!();
    // Numerical Fock oracle from energies only. Each symmetric off-diagonal
    // pair contributes twice to Tr(F dP); for i=j we perturb the same entry
    // twice instead. The denominator below is 2 * 12 * 0.00025 in both cases.
    for i in 0..n {
        for j in 0..=i {
            let sample = |k: f64| {
                let mut a = p.clone();
                let mut b = m.clone();
                for t in [i * n + j, j * n + i] {
                    a[t] += k * 0.00025;
                    b[t] += k * 0.00025;
                }
                let mut e = energy(&a, &m);
                let em = energy(&p, &b);
                e[6] = em[6];
                e[14] = em[12];
                e[15] = em[13];
                e
            };
            let (a, b, c, d) = (sample(-2.), sample(-1.), sample(1.), sample(2.));
            print!("{:.17e} {:.17e}", p[i * n + j], m[i * n + j]);
            for k in 0..16 {
                print!(" {:.17e}", (a[k] - 8. * b[k] + 8. * c[k] - d[k]) / 0.006);
            }
            println!();
        }
    }
}
fn main() {
    if std::env::args().any(|a| a == "--all-z") {
        for a in 1..=103 {
            sample(&[a, 1], &[[0., 0., 0.], [2.8, -0.7, 0.3]], 0., true);
        }
        sample(&[58, 26], &[[0.; 3], [0.2, 0.1, 4.1]], 1., true);
        sample(&[10, 9], &[[0.; 3], [2.5, 0.2, 0.1]], 0., false);
        println!("0 0 0 0");
        return;
    }
    sample(
        &[8, 1, 1],
        &[[0., 0., 0.], [1.8, 0., 0.], [-0.4, 1.7, 0.]],
        0.,
        false,
    );
    sample(
        &[1, 8, 58],
        &[[0.21, -1.43, 0.37], [1.08, 0.27, -0.04], [-1.4, 2.01, 0.82]],
        1.,
        true,
    );
    sample(
        &[6, 9, 26],
        &[[1.1, 0.1, -0.7], [-1.3, -0.7, 0.4], [0.3, 3.2, 1.1]],
        -1.,
        true,
    );
    println!("0 0 0 0");
}
