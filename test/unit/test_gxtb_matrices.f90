! SPDX-License-Identifier: LGPL-3.0-or-later
!> Molecular moment reference, covariance, and distance screening tests for g-xTB 2.0.1.
module test_gxtb_matrices
   use ieee_arithmetic, only : ieee_is_finite
   use testdrive, only : new_unittest, unittest_type, error_type, check
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment, init
   use xtb_gxtb_basis, only : gxtb_basis, build_gxtb_basis
   use xtb_gxtb_matrices, only : gxtb_moments, build_gxtb_moments
   implicit none
   private
   public :: collect_gxtb_matrices
contains
!> Register molecular tests; matrix coordinates and moments are in atomic units.
subroutine collect_gxtb_matrices(testsuite)
   type(unittest_type), allocatable, intent(out) :: testsuite(:)
   testsuite = [new_unittest('axtb-matrices', reference), &
      & new_unittest('covariance', covariance), new_unittest('pair-cutoff', pair_cutoff)]
end subroutine

subroutine reference(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(gxtb_basis) :: basis
   type(gxtb_moments) :: mat
   integer :: i,j,u,ios,nat,n,at(3)
   real(wp) :: xyz(3,3),q(3),cn(3),qe(3),qh(3),cut,ref(11),actual(11),worst
   real(wp), allocatable :: s0(:,:)
   logical :: failed
   call init(env)
   open(newunit=u,file='gxtb-moments.dat',status='old',action='read',iostat=ios)
   call check(error,ios==0)
   if (allocated(error)) return
   read(u,*) nat,n,cut
   call check(error,nat==3.and.n==21)
   if (allocated(error)) return
   do i=1,nat
      read(u,*) at(i),xyz(:,i),q(i),cn(i),qe(i),qh(i)
   end do
   call build_gxtb_basis(env,at,q,cn,basis)
   call env%check(failed)
   call check(error,.not.failed.and.basis%nao==n.and.abs(basis%cutoff-cut)<1.e-12_wp)
   if (allocated(error)) return
   call check(error,maxval(abs(basis%q_scf%value-qe))<1.e-13_wp.and.maxval(abs(basis%q_h0%value-qh))<1.e-13_wp)
   if (allocated(error)) return
   call build_gxtb_moments(env,basis,xyz,mat,s0)
   call env%check(failed)
   call check(error,.not.failed)
   if (allocated(error)) return
   worst=0.0_wp
   do i=1,n
      do j=1,n
         read(u,*) ref
         actual=[mat%s(i,j),s0(i,j),mat%dipole(i,j,:),mat%quadrupole(i,j,:)]
         call check(error,all(ieee_is_finite(actual)))
         if (allocated(error)) return
         worst=max(worst,maxval(abs(actual-ref)))
      end do
   end do
   close(u)
   call check(error,worst<1.e-10_wp)
   if (allocated(error)) return
   call check(error,all(mat%s==transpose(mat%s)).and.all(s0==transpose(s0)))
end subroutine

subroutine covariance(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(gxtb_basis) :: basis
   type(gxtb_moments) :: m,r
   integer, parameter :: perm(3)=[3,1,2], qperm(6)=[6,4,1,5,2,3]
   real(wp) :: xyz(3,2),rot(3,2)
   logical :: failed
   call init(env)
   call build_gxtb_basis(env,[1,1],[0.2_wp,-0.2_wp],[0.4_wp,0.4_wp],basis)
   xyz(:,1)=[0.6_wp,-0.2_wp,0.4_wp]
   xyz(:,2)=[-0.1_wp,0.4_wp,1.8_wp]
   call build_gxtb_moments(env,basis,xyz,m)
   rot=xyz(perm,:)+3.0_wp
   call build_gxtb_moments(env,basis,rot,r)
   call env%check(failed)
   call check(error,.not.failed)
   if (allocated(error)) return
   call check(error,maxval(abs(m%s-r%s))<1.e-12_wp .and. &
      & maxval(abs(m%dipole(:,:,perm)-r%dipole))<1.e-12_wp .and. &
      & maxval(abs(m%quadrupole(:,:,qperm)-r%quadrupole))<1.e-12_wp)
   if (allocated(error)) return
   ! Nearly coincident identical atoms: integral construction must not invert S.
   xyz(:,2)=xyz(:,1)+1.e-10_wp
   call build_gxtb_basis(env,[1,1],[0.0_wp,0.0_wp],[0.0_wp,0.0_wp],basis)
   call build_gxtb_moments(env,basis,xyz,r)
   call check(error,r%s(1,2),1.0_wp,thr=1.e-12_wp)
end subroutine

subroutine pair_cutoff(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(gxtb_basis) :: basis
   type(gxtb_moments) :: m
   real(wp) :: xyz(3,2)
   real(wp), allocatable :: s0(:,:)
   logical :: failed
   call init(env)
   ! Fr has a diffuse p shell. Some primitive pairs survive beyond the 40 bohr cap.
   call build_gxtb_basis(env,[87,87],[0.0_wp,0.0_wp],[1.0_wp,1.0_wp],basis)
   xyz=0.0_wp
   xyz(1,2)=40.0_wp
   call build_gxtb_moments(env,basis,xyz,m,s0)
   call env%check(failed)
   call check(error,.not.failed)
   if (allocated(error)) return
   call check(error,maxval(abs(m%s(:4,5:)))>1.e-10_wp.and.maxval(abs(s0(:4,5:)))>1.e-10_wp)
   if (allocated(error)) return
   xyz(1,2)=40.000001_wp
   call build_gxtb_moments(env,basis,xyz,m,s0)
   call check(error,all(m%s(:4,5:)==0.0_wp).and.all(s0(:4,5:)==0.0_wp).and. &
      & all(m%dipole(5:,:4,:)==0.0_wp).and.all(m%quadrupole(:4,5:,:)==0.0_wp))
   if (allocated(error)) return
   call build_gxtb_moments(env,basis,xyz(:,:1),m,s0)
   call env%check(failed)
   call check(error,failed.and..not.allocated(m%s).and..not.allocated(s0))
end subroutine
end module test_gxtb_matrices
