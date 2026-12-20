! SPDX-License-Identifier: LGPL-3.0-or-later
!> Serialize compiled P1 parameters in reference order (binary64 and signed int64).
!> The test runner provides an isolated working directory.
program gxtb_table_dump
   use iso_fortran_env, only : int64
   use xtb_gxtb_v201
   use xtb_gxtb_basis_data
   use xtb_gxtb_shared
   use xtb_gxtb_d4_data
   implicit none
   integer :: u
   open(newunit=u, file='values', status='new', form='unformatted', access='stream', action='write')
   write(u) int(nshell,int64), cn_rcov, h0_selfenergy, h0_selfenergy_cn, h0_shpoly2, &
      & h0_diat_scale, h0_exp_scale, h0_k0_scale, h0_k2_scale, h0_k3_scale, h0_dip_scale, &
      & rvdw_scale, acp_level, acp_exp, int(acp_n,int64), int(acp_l,int64), ref_occ, &
      & zeff_shell, increment, rep_alpha, rep_zeff, rep_cn, rep_q, rep_roffset, rep_k1, &
      & ipea, ipea_cn, shell_hubbard, hubbard_cn, hubbard, hubbard_deriv, aes_dip_scale, &
      & wll_scale, spin_w0, fock_shell_hubbard, fock_avg_exp, fock_cscale, fock_crad, &
      & onecx, pg_h0_kshell, pg_h0_shpoly2, pg_tb3_kshell, pg_tb4_kshell, pg_fock_offdiag, &
      & pg_fock_kq, eeqbc_chi, eeqbc_eta, eeqbc_rad, eeqbc_kcnchi, eeqbc_kqchi, eeqbc_cap, &
      & eeqbc_cov_radii, eeqbc_avg_cn, eeqbc_rvdw_scale, d4_refq, d4_refh, d4_rcov
   write(u) qv_weights, int(first_shell,int64), int(angular,int64), int(first_primitive,int64), alpha, c0, c1
   write(u) pauling_en, cn_avg, vdw_rad_packed, rcov_basis_cn, gmunu, k3_pair, d4_refcn, d4_refcovcn, d4_tanh
   write(u) r4_over_r2, int(refn,int64), hcount, ascale, int(refsys,int64), alphaiw, sscale, secaiw
   close(u)
end program gxtb_table_dump
