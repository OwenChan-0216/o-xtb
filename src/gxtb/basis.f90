! SPDX-License-Identifier: LGPL-3.0-or-later
!> g-xTB 2.0.1 q-vSZP basis (Froitzheim et al., doi:10.26434/chemrxiv-2025-bjxvt).
!> Adapted from axtb 296b286, gxtb/src/basis.rs and qvszp.rs.
module xtb_gxtb_basis
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_constants, only : pi
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_parameters, only : gxtb_element, gxtb_shell, get_gxtb_element, gxtb_max_prim, gxtb_max_z
   use xtb_gxtb_v201, only : nshell
   implicit none
   private
   public :: gxtb_cgto, gxtb_basis, build_gxtb_basis, contract_gxtb_shell
   real(wp), parameter, public :: gxtb_intcut = 25.0_wp

   !> Cartesian contraction normalized for x^l, alpha in bohr^-2. dc is
   !> d(coeff)/d(q_eff), before the chain rule for EEQ charge and basis CN.
   type :: gxtb_cgto
      integer :: l = 0, nprim = 0
      real(wp) :: alpha(gxtb_max_prim) = 0.0_wp
      real(wp) :: coeff(gxtb_max_prim) = 0.0_wp
      real(wp) :: dc(gxtb_max_prim) = 0.0_wp
   end type

   !> Effective basis charge (e) and partials at fixed CN and fixed charge, respectively.
   type :: basis_charge
      real(wp) :: value, dq, dcn
   end type

   !> Geometry-specific SCF and H0 contractions, sharing a one-based AO layout.
   !> Shell and AO offsets have end sentinels. Pair cutoff in bohr uses the SCF exponents only.
   type :: gxtb_basis
      integer :: nat = 0, nsh = 0, nao = 0
      real(wp) :: cutoff = 0.0_wp
      integer, allocatable :: first_shell(:), first_ao(:), shell_atom(:), ao_shell(:)
      type(basis_charge), allocatable :: q_scf(:), q_h0(:)
      type(gxtb_cgto), allocatable :: scf(:), h0(:)
   end type

contains

pure function effective(k,q,cn) result(qe)
   real(wp), intent(in) :: k(4), q, cn
   type(basis_charge) :: qe
   real(wp) :: root
   root = sqrt(cn+1.e-12_wp)
   qe%value = k(1)*(q-k(2)*q*q) + k(3)*(root-1.e-6_wp) + k(4)*q*cn
   qe%dq = k(1)*(1.0_wp-2.0_wp*k(2)*q) + k(4)*cn
   qe%dcn = k(3)/(2.0_wp*root) + k(4)*q
end function effective

!> Normalize a tabulated shell at effective charge qe (e); scale is 1 for SCF
!> and the per-shell H0 exponent multiplier otherwise. Returns its analytic response.
subroutine contract_gxtb_shell(env, shell, scale, qe, cg)
   type(TEnvironment), intent(inout) :: env
   type(gxtb_shell), intent(in) :: shell
   real(wp), intent(in) :: scale, qe
   type(gxtb_cgto), intent(out) :: cg
   real(wp) :: raw(gxtb_max_prim), ov(gxtb_max_prim), norm, s, ds
   integer :: i, n, l
   n = shell%nprim
   l = shell%l
   if (n<1 .or. n>gxtb_max_prim .or. l<0 .or. l>3 .or. .not.ieee_is_finite(qe) &
      & .or. .not.ieee_is_finite(scale)) then
      call env%error('Invalid q-vSZP shell or charge', 'contract_gxtb_shell')
      return
   end if
   if (.not.all(ieee_is_finite(shell%alpha(:n))) .or. .not.all(ieee_is_finite(shell%c0(:n))) &
      & .or. .not.all(ieee_is_finite(shell%c1(:n)))) then
      call env%error('Nonfinite q-vSZP primitive', 'contract_gxtb_shell')
      return
   end if
   if (scale<=0.0_wp .or. any(shell%alpha(:n)<=0.0_wp)) then
      call env%error('Nonpositive Gaussian exponent', 'contract_gxtb_shell')
      return
   end if
   cg%alpha(:n) = scale*shell%alpha(:n)
   raw(:n) = shell%c0(:n)+shell%c1(:n)*qe
   associate(a => cg%alpha(:n))
      ! ov = O raw for the normalized primitive overlap metric O.
      do i = 1, n
         ov(i) = sum(raw(:n)*(2.0_wp*sqrt(a*a(i))/(a+a(i)))**(l+1.5_wp))
      end do
      s = dot_product(raw(:n),ov(:n))
      ds = dot_product(shell%c1(:n),ov(:n)) ! half of d s / d qe
      if (.not.ieee_is_finite(s)) then
         call env%error('Nonfinite q-vSZP norm', 'contract_gxtb_shell')
         return
      end if
      if (s<=tiny(s)) then
         call env%error('Zero q-vSZP contraction', 'contract_gxtb_shell')
         return
      end if
      cg%l = l
      cg%nprim = n
      norm = 1.0_wp/sqrt(s)
      do i = 1, l
         norm = norm*sqrt(4.0_wp/(2*i-1))
      end do
      cg%coeff(:n) = norm*(2.0_wp*a/pi)**0.75_wp * a**(0.5_wp*l)
      cg%dc(:n) = cg%coeff(:n)*(shell%c1(:n)-raw(:n)*(ds/s))
      cg%coeff(:n) = cg%coeff(:n)*raw(:n)
   end associate
end subroutine contract_gxtb_shell

!> Build both q-vSZP bases from atomic numbers, EEQ-BC charges (e) and
!> dimensionless basis coordination numbers, not the SCF Mulliken charges.
subroutine build_gxtb_basis(env, at, q, cn, basis)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: at(:)
   real(wp), intent(in) :: q(:), cn(:)
   type(gxtb_basis), intent(out) :: basis
   type(gxtb_element) :: el
   integer :: n, m, i, k, s, ao
   real(wp) :: amin
   logical :: failed
   n = size(at)
   if (n==0 .or. size(q)/=n .or. size(cn)/=n .or. any(at<1) .or. any(at>gxtb_max_z)) then
      call env%error('Invalid elements or basis input sizes', 'build_gxtb_basis')
      return
   end if
   if (.not.all(ieee_is_finite(q)) .or. .not.all(ieee_is_finite(cn))) then
      call env%error('Nonfinite EEQ charge or basis CN', 'build_gxtb_basis')
      return
   end if
   if (any(cn<0.0_wp)) then
      call env%error('Negative basis CN', 'build_gxtb_basis')
      return
   end if
   m = sum(nshell(at))
   allocate(basis%first_shell(n+1), basis%first_ao(m+1), basis%shell_atom(m), &
      & basis%q_scf(n), basis%q_h0(n), basis%scf(m), basis%h0(m))
   amin = huge(1.0_wp)
   s = 0
   ao = 1
   do i = 1, n
      call get_gxtb_element(env,at(i),el)
      call env%check(failed)
      if (failed) return
      basis%first_shell(i) = s+1
      basis%q_scf(i) = effective(el%scf_weights,q(i),cn(i))
      basis%q_h0(i) = effective(el%h0_weights,q(i),cn(i))
      do k = 1, el%nshell
         s = s+1
         basis%shell_atom(s) = i
         basis%first_ao(s) = ao
         associate(sh => el%shell(k))
            call contract_gxtb_shell(env,sh,1.0_wp,basis%q_scf(i)%value,basis%scf(s))
            call env%check(failed)
            if (failed) return
            call contract_gxtb_shell(env,sh,sh%h0_scale,basis%q_h0(i)%value,basis%h0(s))
            call env%check(failed)
            if (failed) return
            amin = min(amin,minval(sh%alpha(:sh%nprim)))
            ao = ao+2*sh%l+1
         end associate
      end do
   end do
   basis%nat = n
   basis%nsh = m
   basis%nao = ao-1
   basis%first_shell(n+1) = m+1
   basis%first_ao(m+1) = ao
   allocate(basis%ao_shell(ao-1))
   do s = 1, m
      basis%ao_shell(basis%first_ao(s):basis%first_ao(s+1)-1) = s
   end do
   basis%cutoff = min(40.0_wp, sqrt(2.0_wp*gxtb_intcut/amin))
end subroutine build_gxtb_basis
end module xtb_gxtb_basis
