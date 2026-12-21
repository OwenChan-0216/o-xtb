! SPDX-License-Identifier: LGPL-3.0-or-later
!> g-xTB 2.0.1 fixed-density evaluation in atomic units. Term ordering follows
!> the independent test exporter, not an SCF iteration or a total energy.
module xtb_gxtb_fixed
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_v201, only : ref_occ
   use xtb_gxtb_geometry, only : gxtb_geometry,prepare_gxtb_geometry
   use xtb_gxtb_basis, only : gxtb_basis,build_gxtb_basis
   use xtb_gxtb_matrices, only : gxtb_moments,build_gxtb_moments
   use xtb_gxtb_electrostatics, only : electrostatic_terms
   use xtb_gxtb_h0, only : one_electron
   use xtb_gxtb_exchange, only : exchange_terms
   use xtb_gxtb_revd4, only : dispersion_terms
   implicit none
   private
   public :: fixed_geometry,prepare_fixed,evaluate_fixed,initial_fock
   !> Consistent geometry snapshot. Rebuild for a change of coordinates or charge.
   type :: fixed_geometry
      private
      integer, allocatable :: z(:)
      real(wp), allocatable :: xyz(:,:),scale(:,:),h(:,:,:),eeq(:)
      type(gxtb_basis) :: b
      type(gxtb_moments) :: ints
   end type
contains

!> Prepare the one-electron matrices for xyz in bohr and total charge in e.
!> Return the AO dimension and separate, density-independent core increment (Eh).
subroutine prepare_fixed(env,z,xyz,charge,state,nao,core)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge
   type(fixed_geometry), intent(out) :: state
   integer, intent(out) :: nao
   real(wp), intent(out) :: core
   type(gxtb_geometry) :: g
   logical :: failed
   nao=0
   core=0.0_wp
   call prepare_gxtb_geometry(env,z,xyz,charge,g)
   call env%check(failed)
   if (failed) return
   call build_gxtb_basis(env,z,g%q,g%basis_cn,state%b)
   call env%check(failed)
   if (failed) return
   call build_gxtb_moments(env,state%b,xyz,state%ints)
   call env%check(failed)
   if (failed) return
   call one_electron(env,z,xyz,g%cn,state%b,state%ints,state%h)
   call env%check(failed)
   if (failed) return
   state%xyz=xyz
   state%scale=g%scale
   state%eeq=g%q
   state%z=z
   nao=state%b%nao
   core=g%core
end subroutine

!> Cold start: distribute EEQ-BC over reference occupations, with zero
!> density, moments and spin. Return overlap, neutral electron count and
!> initial Fock in Eh. This is not a physical density evaluation.
subroutine initial_fock(env,state,s,neutral,fock)
   type(TEnvironment), intent(inout) :: env
   type(fixed_geometry), intent(in) :: state
   real(wp), allocatable, intent(out) :: s(:,:),fock(:,:)
   real(wp), intent(out) :: neutral
   real(wp), allocatable :: zero(:,:),f(:,:,:),pot(:)
   real(wp) :: e(7),ed(2)
   integer :: n,a,i,j,k
   logical :: failed
   if (.not.allocated(state%z)) then
      call env%error('Unprepared SCF geometry','initial_fock')
      return
   end if
   associate(b=>state%b)
      n=b%nao
      allocate(zero(n,n),pot(b%nat))
      zero=0.0_wp
      s=state%ints%s
      neutral=0.0_wp
      do i=1,b%nsh
         a=b%shell_atom(i)
         neutral=neutral+ref_occ(i-b%first_shell(a)+1,state%z(a))
      end do
      call electrostatic_terms(env,state%z,state%xyz,state%scale,b,state%ints,zero,zero,e,f,guess=state%eeq)
      call env%check(failed)
      if (failed) return
      call dispersion_terms(state%z,state%xyz,state%eeq,ed,pot)
      fock=sum(state%h,dim=3)+sum(f(:,:,:6),dim=3)
      do i=1,n
         a=b%shell_atom(b%ao_shell(i))
         do j=1,n
            k=b%shell_atom(b%ao_shell(j))
            fock(i,j)=fock(i,j)-0.5_wp*s(i,j)*(pot(a)+pot(k))
         end do
      end do
   end associate
end subroutine

!> Evaluate 14 terms (Eh) and their nonzero Fock blocks (Eh). P=Pa+Pb,
!> M=Pa-Pb. F(:,:,1:14) holds P derivatives except slot 7 (spin, M only).
!> Slots 15:16 are the additional M derivatives of exchange and bond order.
!> Terms: isotropic 1:4, repulsion, AES, spin, H0, anisotropy, ACP, revD4
!> two-body and ATM, exchange, bond order. Core increment is not included.
subroutine evaluate_fixed(env,state,p,m,e,f)
   type(TEnvironment), intent(inout) :: env
   type(fixed_geometry), intent(in) :: state
   real(wp), intent(in) :: p(:,:),m(:,:)
   real(wp), intent(out) :: e(14)
   real(wp), allocatable, intent(out) :: f(:,:,:)
   real(wp), allocatable :: qs(:),qa(:),pot(:),first(:,:,:),fp(:,:,:),fm(:,:,:)
   integer :: i,j,n,a,c
   logical :: failed
   if (.not.allocated(state%z)) then
      call env%error('Unprepared fixed-density geometry','evaluate_fixed')
      return
   end if
   associate(b=>state%b,s=>state%ints%s)
      call electrostatic_terms(env,state%z,state%xyz,state%scale,b,state%ints,p,m,e(:7),first,qs,qa)
      call env%check(failed)
      if (failed) return
      n=b%nao
      allocate(f(n,n,16),pot(b%nat))
      f(:,:,:7)=first
      deallocate(first)
      f(:,:,8:10)=state%h
      do i=8,10
         e(i)=sum(p*f(:,:,i))
      end do
      call dispersion_terms(state%z,state%xyz,qa,e(11:12),pot)
      do i=1,n
         a=b%shell_atom(b%ao_shell(i))
         do j=1,n
            c=b%shell_atom(b%ao_shell(j))
            f(i,j,11)=-0.5_wp*(pot(a)+pot(c))*s(i,j)
         end do
      end do
      f(:,:,12)=0.0_wp
      call exchange_terms(state%z,state%xyz,b,s,qs,p,m,e(13:14),fp,fm)
      f(:,:,13:14)=fp
      f(:,:,15:16)=fm
   end associate
   if (.not.all(ieee_is_finite(e)).or..not.all(ieee_is_finite(f))) &
      & call env%error('Nonfinite fixed-density result','evaluate_fixed')
end subroutine
end module xtb_gxtb_fixed
