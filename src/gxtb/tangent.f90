! SPDX-License-Identifier: LGPL-3.0-or-later
!> g-xTB 2.0.1 analytic fixed-AO-density Cartesian perturbations.
!> See axtb 296b286 gxtb/src/{tangent,analytic}.rs. Here the derivatives
!> of the geometry-dependent potentials are also evaluated analytically.
module xtb_gxtb_tangent
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_geometry, only : gxtb_geometry,prepare_gxtb_geometry,geometry_tangent
   use xtb_gxtb_basis, only : gxtb_basis,build_gxtb_basis
   use xtb_gxtb_matrices, only : gxtb_moments,build_gxtb_moments,moments_tangent
   use xtb_gxtb_electrostatics, only : electrostatic_tangent
   use xtb_gxtb_h0, only : one_electron_tangent
   use xtb_gxtb_exchange, only : exchange_tangent
   use xtb_gxtb_revd4, only : dispersion_kernel
   implicit none
   private
   public :: tangent_geometry,prepare_tangent,fixed_tangent,apply_tangent

   !> Read-only geometry shared across perturbations at one reference (bohr).
   type :: tangent_geometry
      private
      integer, allocatable :: z(:)
      real(wp), allocatable :: xyz(:,:)
      type(gxtb_geometry) :: g
      type(gxtb_basis) :: b
      type(gxtb_moments) :: ints
   end type
contains

!> Prepare the EEQ-BC solution, dual basis and SCF moments at xyz (bohr).
subroutine prepare_tangent(env,z,xyz,charge,state)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge
   type(tangent_geometry), intent(out) :: state
   logical :: failed
   call prepare_gxtb_geometry(env,z,xyz,charge,state%g)
   call env%check(failed)
   if (failed) return
   call build_gxtb_basis(env,z,state%g%q,state%g%basis_cn,state%b)
   call env%check(failed)
   if (failed) return
   call build_gxtb_moments(env,state%b,xyz,state%ints)
   call env%check(failed)
   if (failed) return
   state%xyz=xyz
   state%z=z
end subroutine

!> One-shot fixed-density variation. P and M are total and spin density;
!> for a unit Cartesian direction ds and df have units 1/bohr and Eh/bohr.
subroutine fixed_tangent(env,z,xyz,charge,p,m,dx,ds,df)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge,p(:,:),m(:,:),dx(:,:)
   real(wp), allocatable, intent(out) :: ds(:,:),df(:,:,:)
   type(tangent_geometry) :: state
   logical :: failed
   call prepare_tangent(env,z,xyz,charge,state)
   call env%check(failed)
   if (failed) return
   call apply_tangent(env,state,p,m,dx,ds,df)
end subroutine

!> Apply a nuclear direction dx to S and the 16 evaluate_fixed Fock slots.
!> Includes the changing basis and Mulliken moments, not the SCF dP response.
subroutine apply_tangent(env,state,p,m,dx,ds,df)
   type(TEnvironment), intent(inout) :: env
   type(tangent_geometry), intent(in) :: state
   real(wp), intent(in) :: p(:,:),m(:,:),dx(:,:)
   real(wp), allocatable, intent(out) :: ds(:,:),df(:,:,:)
   type(gxtb_moments) :: di
   integer :: n,na,i,j,a,c
   real(wp), allocatable :: dcn(:),dbcn(:),deeq(:),dqs(:),dqh(:),dscale(:,:),pot(:),dpot(:)
   real(wp), allocatable :: qs(:),qa(:),dsh(:),dat(:),slots(:,:,:)
   logical :: failed
   if (.not.allocated(state%z)) then
      call env%error('Unprepared perturbation geometry','apply_tangent')
      return
   end if
   associate(z=>state%z,xyz=>state%xyz,b=>state%b,g=>state%g,ints=>state%ints)
      n=b%nao; na=b%nat
      if (any(shape(dx)/=[3,na]).or.any(shape(p)/=[n,n]).or.any(shape(m)/=[n,n]).or. &
         & .not.all(ieee_is_finite(dx)).or..not.all(ieee_is_finite(p)).or..not.all(ieee_is_finite(m))) then
         call env%error('Invalid geometry perturbation or density','apply_tangent')
         return
      end if
      if (maxval(abs(p-transpose(p)))>1.e-10_wp.or.maxval(abs(m-transpose(m)))>1.e-10_wp) then
         call env%error('Asymmetric reference density','apply_tangent')
         return
      end if
      allocate(dcn(na),dbcn(na),deeq(na),pot(na),dpot(na),slots(n,n,16))
      call geometry_tangent(env,g,dx,dcn,dbcn,deeq)
      call env%check(failed)
      if (failed) return
      dqs=b%q_scf%dq*deeq+b%q_scf%dcn*dbcn
      dqh=b%q_h0%dq*deeq+b%q_h0%dcn*dbcn
      dscale=g%dscale*spread(dcn,2,4)
      call moments_tangent(env,b,xyz,dx,dqs,di)
      call env%check(failed)
      if (failed) return
      call electrostatic_tangent(env,z,xyz,g%scale,b,ints,p,m,dx,dscale,di,slots(:,:,:7),qs,qa,dsh,dat)
      call env%check(failed)
      if (failed) return
      call one_electron_tangent(env,z,xyz,g%cn,b,ints,dx,dcn,dqs,dqh,di,slots(:,:,8:10))
      call env%check(failed)
      if (failed) return
      call dispersion_kernel(z,xyz,qa,dat,dpot,dx,pot)
      do j=1,n
         c=b%shell_atom(b%ao_shell(j))
         do i=1,n
            a=b%shell_atom(b%ao_shell(i))
            slots(i,j,11)=-0.5_wp*((dpot(a)+dpot(c))*ints%s(i,j)+(pot(a)+pot(c))*di%s(i,j))
         end do
      end do
      slots(:,:,12)=0.0_wp ! ATM has no density-dependent Fock term.
      call exchange_tangent(z,xyz,b,ints%s,qs,p,m,dx,di%s,dsh,slots(:,:,13:14),slots(:,:,15:16))
      if (.not.all(ieee_is_finite(slots)).or..not.all(ieee_is_finite(di%s))) then
         call env%error('Nonfinite fixed-density perturbation','apply_tangent')
         return
      end if
      call move_alloc(di%s,ds)
      call move_alloc(slots,df)
   end associate
end subroutine
end module xtb_gxtb_tangent
