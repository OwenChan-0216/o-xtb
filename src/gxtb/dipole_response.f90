! SPDX-License-Identifier: LGPL-3.0-or-later
!> Analytic directional molecular dipole response for g-xTB 2.0.1.
!> Adapted from axtb 296b286 crates/gxtb/src/{analytic,response}.rs.
module xtb_gxtb_dipole_response
   use, intrinsic :: ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_geometry, only : gxtb_geometry, prepare_gxtb_geometry, geometry_tangent
   use xtb_gxtb_basis, only : gxtb_basis, build_gxtb_basis
   use xtb_gxtb_matrices, only : gxtb_moments, build_gxtb_moments, moments_tangent
   implicit none
   private
   public :: dipole_response
contains

!> Directional derivative of sum_A(q_A R_A + mu_A), in electron units.
!> xyz and dx are in bohr; density and dp are spin-resolved AO matrices.
!> This differentiates the supplied density analytically and performs no SCF.
subroutine dipole_response(env,z,xyz,charge,density,dp,dx,dmu)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:), charge, density(:,:,:), dp(:,:,:), dx(:,:)
   real(wp), intent(out) :: dmu(3)
   type(gxtb_geometry) :: geom
   type(gxtb_basis) :: basis
   type(gxtb_moments) :: ints, dints
   real(wp), allocatable :: dcn(:), dbcn(:), deeq(:), dqeff(:), p(:,:), dpa(:,:)
   real(wp), allocatable :: qa(:), dqa(:), datomic_dip(:,:)
   integer :: nat, nao, sh, i, j, s, atom
   logical :: failed

   dmu=0.0_wp
   nat=size(z)
   if (nat<1.or.any(shape(xyz)/=[3,nat]).or.any(shape(dx)/=[3,nat]) .or. &
       size(density,1)<1.or.size(density,1)/=size(density,2).or.size(density,3)<1.or.size(density,3)>2.or. &
       any(shape(dp)/=shape(density)).or..not.ieee_is_finite(charge).or. &
       .not.all(ieee_is_finite(xyz)).or..not.all(ieee_is_finite(dx)).or. &
       .not.all(ieee_is_finite(density)).or..not.all(ieee_is_finite(dp))) then
      call env%error('Invalid dipole response inputs','dipole_response')
      return
   end if
   do s=1,size(density,3)
      if (maxval(abs(density(:,:,s)-transpose(density(:,:,s))))>1.e-10_wp.or. &
          maxval(abs(dp(:,:,s)-transpose(dp(:,:,s))))>1.e-10_wp) then
         call env%error('Asymmetric density in dipole response','dipole_response')
         return
      end if
   end do

   call prepare_gxtb_geometry(env,z,xyz,charge,geom)
   call env%check(failed)
   if (failed) return
   call build_gxtb_basis(env,z,geom%q,geom%basis_cn,basis)
   call env%check(failed)
   if (failed) return
   nao=basis%nao
   if (size(density,1)/=nao) then
      call env%error('Dipole response density does not match prepared AO basis','dipole_response')
      return
   end if
   call build_gxtb_moments(env,basis,xyz,ints)
   call env%check(failed)
   if (failed) return

   allocate(dcn(nat),dbcn(nat),deeq(nat),dqeff(nat),p(nao,nao),dpa(nao,nao), &
      & qa(nat),dqa(nat),datomic_dip(3,nat))
   call geometry_tangent(env,geom,dx,dcn,dbcn,deeq)
   call env%check(failed)
   if (failed) return
   dqeff=basis%q_scf%dq*deeq+basis%q_scf%dcn*dbcn
   call moments_tangent(env,basis,xyz,dx,dqeff,dints)
   call env%check(failed)
   if (failed) return

   p=sum(density,dim=3)
   dpa=sum(dp,dim=3)
   qa=0.0_wp
   dqa=0.0_wp
   datomic_dip=0.0_wp
   do sh=1,basis%nsh
      atom=basis%shell_atom(sh)
      do i=basis%first_ao(sh),basis%first_ao(sh+1)-1
         do j=1,nao
            qa(atom)=qa(atom)-p(i,j)*ints%s(i,j)
            dqa(atom)=dqa(atom)-dpa(i,j)*ints%s(i,j)-p(i,j)*dints%s(i,j)
            datomic_dip(:,atom)=datomic_dip(:,atom)-dpa(i,j)*ints%dipole(i,j,:) &
               & -p(i,j)*dints%dipole(i,j,:)
         end do
      end do
   end do
   ! Add fixed element/shell reference populations to the Mulliken charges.
   call add_reference_occupations(z,basis,qa)
   dmu=sum(spread(dqa,1,3)*xyz,dim=2)+sum(spread(qa,1,3)*dx,dim=2)+sum(datomic_dip,dim=2)
   if (.not.all(ieee_is_finite(dmu))) then
      dmu=0.0_wp
      call env%error('Nonfinite molecular dipole response','dipole_response')
   end if
end subroutine dipole_response

!> Add the fixed shell reference populations used by electrostatic_terms.
subroutine add_reference_occupations(z,basis,qa)
   use xtb_gxtb_v201, only : ref_occ
   integer, intent(in) :: z(:)
   type(gxtb_basis), intent(in) :: basis
   real(wp), intent(inout) :: qa(:)
   integer :: sh, atom
   do sh=1,basis%nsh
      atom=basis%shell_atom(sh)
      qa(atom)=qa(atom)+ref_occ(sh-basis%first_shell(atom)+1,z(atom))
   end do
end subroutine add_reference_occupations
end module xtb_gxtb_dipole_response
