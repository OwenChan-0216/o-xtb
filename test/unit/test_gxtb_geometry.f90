! SPDX-License-Identifier: LGPL-3.0-or-later
!> Atomic-unit g-xTB geometry reference and independent derivative checks.
module test_gxtb_geometry
   use testdrive, only : new_unittest, unittest_type, error_type, check
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment, init
   use xtb_gxtb_geometry
   use xtb_gxtb_basis, only : gxtb_basis,build_gxtb_basis
   use xtb_gxtb_integrals, only : gxtb_shell_pair
   use ieee_arithmetic, only : ieee_is_finite
   implicit none
   private
   public :: collect_gxtb_geometry
contains
!> Register P3 geometry checks.
subroutine collect_gxtb_geometry(testsuite)
   type(unittest_type), allocatable, intent(out) :: testsuite(:)
   testsuite=[new_unittest('geometry-reference',reference), new_unittest('basis-chain',chain), &
      & new_unittest('reject-singular',reject)]
end subroutine

subroutine reference(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(gxtb_geometry) :: g
   integer :: u,i,n,z(4),cases,ios
   real(wp) :: xyz(3,4),ref(12,4),w(4),grad(3,4),actual(12),charge,core,worst,res
   logical :: failed
   call init(env)
   open(newunit=u,file='gxtb-geometry.dat',status='old',action='read',iostat=ios)
   call check(error,ios==0)
   if (allocated(error)) return
   cases=0
   worst=0.0_wp
   res=0.0_wp
   do
      read(u,*) n,charge,core
      if (n==0) exit
      call check(error,n>=1.and.n<=4)
      if (allocated(error)) return
      cases=cases+1
      do i=1,n
         read(u,*) z(i),xyz(:,i),ref(:,i)
         w(i)=real(i,wp)
      end do
      call prepare_gxtb_geometry(env,z(:n),xyz(:,:n),charge,g)
      call env%check(failed)
      call check(error,.not.failed)
      if (allocated(error)) return
      call geometry_gradient(env,g,w(:n),w(:n),w(:n),grad(:,:n))
      call env%check(failed)
      call check(error,.not.failed.and.maxval(abs(sum(grad(:,:n),dim=2)))<1.e-11_wp)
      if (allocated(error)) return
      ! The count rounds to zero at this range. Its analytic derivative
      ! still distinguishes the inclusive boundary from the exterior.
      if (n==2) then
         block
            real(wp) :: isolated(3,2),zero(2)
            zero=0.0_wp
            call geometry_gradient(env,g,zero,w(:2),zero,isolated)
            call env%check(failed)
            call check(error,.not.failed.and.((norm2(isolated)>0.0_wp).eqv.(xyz(1,2)<=25.0_wp)))
            if (allocated(error)) return
         end block
      end if
      res=max(res,abs(sum(g%q)-charge))
      worst=max(worst,abs(g%core-core))
      do i=1,n
         actual=[g%cn(i),g%basis_cn(i),g%bc_cn(i),g%qloc(i),g%q(i),g%scale(i,:),grad(:,i)]
         call check(error,all(ieee_is_finite(actual)))
         if (allocated(error)) return
         worst=max(worst,maxval(abs(actual-ref(:,i))))
      end do
   end do
   close(u)
   write(*,*) 'P3 cases, maximum component error, charge residual:',cases,worst,res
   call check(error,cases==109.and.worst<=1.e-9_wp.and.res<=1.e-10_wp)
end subroutine

subroutine chain(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   real(wp) :: xyz(3,3),x(3,3),grad(3,3),v,f(-2:2),h,fd,worst
   integer :: i,j,k,t
   logical :: failed
   call init(env)
   xyz=reshape([0.21_wp,-1.43_wp,0.37_wp,1.08_wp,0.27_wp,-0.04_wp,-1.4_wp,2.01_wp,0.82_wp],[3,3])
   call probe(env,xyz,v,grad)
   call probe(env,xyz+7.0_wp,f(0))
   call check(error,abs(f(0)-v)<1.e-11_wp)
   if (allocated(error)) return
   worst=0.0_wp
   do t=1,2
      h=4.e-4_wp/t
      do i=1,3
         do j=1,3
            do k=-2,2
               if (k==0) cycle
               x=xyz
               x(j,i)=x(j,i)+k*h
               call probe(env,x,f(k))
            end do
            fd=(f(-2)-8*f(-1)+8*f(1)-f(2))/(12*h)
            worst=max(worst,abs(fd-grad(j,i)))
         end do
      end do
   end do
   call env%check(failed)
   write(*,*) 'P3 chain maximum FD error:',worst
   call check(error,.not.failed.and.worst<1.e-9_wp.and.norm2(grad(:,3))>1.e-6_wp)
end subroutine

! Include a third center that changes contractions but not the H-O separation.
subroutine probe(env,xyz,value,grad)
   type(TEnvironment), intent(inout) :: env
   real(wp), intent(in) :: xyz(3,3)
   real(wp), intent(out) :: value
   real(wp), optional, intent(out) :: grad(3,3)
   type(gxtb_geometry) :: g
   type(gxtb_basis) :: b
   integer, parameter :: z(*)=[1,8,58]
   real(wp) :: s(10,7,7),dr(10,7,7,3),di(10,7,7),dj(10,7,7),w(3)
   logical :: failed
   call prepare_gxtb_geometry(env,z,xyz,1.0_wp,g)
   call env%check(failed)
   if (failed) return
   call build_gxtb_basis(env,z,g%q,g%basis_cn,b)
   call env%check(failed)
   if (failed) return
   call gxtb_shell_pair(env,b%scf(1),b%scf(2),xyz(:,1)-xyz(:,2),s,dr,di,dj)
   value=s(1,1,1)+sum(g%scale)
   if (present(grad)) then
      w=[di(1,1,1),dj(1,1,1),0.0_wp]
      call geometry_gradient(env,g,w*b%q_scf%dq,sum(g%dscale,dim=2),w*b%q_scf%dcn,grad)
      grad(:,1)=grad(:,1)+dr(1,1,1,:)
      grad(:,2)=grad(:,2)-dr(1,1,1,:)
   end if
end subroutine

subroutine reject(error)
   type(error_type), allocatable, intent(out) :: error
   type(gxtb_geometry) :: g
   real(wp) :: a(3,3),xyz(3,2)
   real(wp), allocatable :: lu(:,:),y(:)
   integer, allocatable :: piv(:)
   logical :: failed
   integer :: i
   xyz=0.0_wp
   do i=1,4
      block
         type(TEnvironment) :: env
         call init(env)
         select case(i)
         case(1,2)
            a=1.0_wp
            a(3,3)=0.0_wp
            if (i==2) a(1,1)=1.0_wp+1.e-14_wp
            call solve_gxtb_charges(env,a,[0.0_wp,0.0_wp,0.0_wp],lu,piv,y)
         case(3)
            call prepare_gxtb_geometry(env,[1,8],xyz,0.0_wp,g)
         case(4)
            call prepare_gxtb_geometry(env,[104],xyz(:,:1),0.0_wp,g)
         end select
         call env%check(failed)
         call check(error,failed)
         if (allocated(error)) return
      end block
   end do
end subroutine
end module test_gxtb_geometry
