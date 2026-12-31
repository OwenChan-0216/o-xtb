! SPDX-License-Identifier: LGPL-3.0-or-later
!> P2: all ordered s/p/d/f pairs, including both charge partials and the moving multipole origin.
module test_gxtb_integrals
   use testdrive, only : new_unittest, unittest_type, error_type, check
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment, init
   use xtb_gxtb_parameters, only : get_gxtb_element, gxtb_element
   use xtb_gxtb_basis, only : gxtb_cgto, contract_gxtb_shell
   use xtb_gxtb_integrals, only : gxtb_shell_pair
   implicit none
   private
   public :: collect_gxtb_integrals
contains
!> Register shell-pair tests (atomic units).
subroutine collect_gxtb_integrals(testsuite)
   type(unittest_type), allocatable, intent(out) :: testsuite(:)
   testsuite = [new_unittest('shell-response', shell_response), &
      & new_unittest('origin-and-order', origin_order), new_unittest('screening', screening)]
end subroutine

subroutine shell_response(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(gxtb_element) :: el
   type(gxtb_cgto) :: a,b,ap,bp
   real(wp), parameter :: r(3)=[1.31_wp,-0.43_wp,0.73_wp], qi=-0.15_wp, qj=0.35_wp
   real(wp) :: v(10,7,7), g(10,7,7,3), di(10,7,7), dj(10,7,7)
   real(wp) :: overlap(7,7)
   real(wp) :: samples(10,7,7,-2:2), fd(10,7,7), exact(10,7,7), x(3), scale, h
   integer :: i,j,k,m,t
   logical :: failed
   call init(env)
   call get_gxtb_element(env,58,el)
   do i=1,4
      scale=el%shell(i)%h0_scale
      call contract_gxtb_shell(env,el%shell(i),scale,qi,a)
      do j=1,4
         call contract_gxtb_shell(env,el%shell(j),1.0_wp,qj,b)
         call gxtb_shell_pair(env,a,b,r,v,g,di,dj,overlap=overlap)
         call check(error,maxval(abs(overlap-v(1,:,:)))<1.e-14_wp)
         if (allocated(error)) return
         call check(error,maxval(abs(v(5,:,:)+v(7,:,:)+v(10,:,:)))<1.e-12_wp)
         if (allocated(error)) return
         do k=1,5
            select case(k)
            case(1:3)
               exact=g(:,:,:,k)
            case(4)
               exact=di
            case(5)
               exact=dj
            end select
            do t=1,2
               h=4.e-4_wp/t
               do m=-2,2
                  if (m==0) cycle
                  x=r
                  ap=a
                  bp=b
                  select case(k)
                  case(1:3)
                     x(k)=x(k)+m*h
                  case(4)
                     call contract_gxtb_shell(env,el%shell(i),scale,qi+m*h,ap)
                  case(5)
                     call contract_gxtb_shell(env,el%shell(j),1.0_wp,qj+m*h,bp)
                  end select
                  call gxtb_shell_pair(env,ap,bp,x,samples(:,:,:,m))
               end do
               fd=(samples(:,:,:,-2)-8*samples(:,:,:,-1)+8*samples(:,:,:,1)-samples(:,:,:,2))/(12*h)
               call check(error,maxval(abs(fd-exact))<1.e-7_wp)
               if (allocated(error)) return
            end do
         end do
      end do
   end do
   call env%check(failed)
   call check(error,.not.failed)
end subroutine

subroutine origin_order(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(gxtb_element) :: el
   type(gxtb_cgto) :: a,b
   real(wp) :: v(10,7,7), rev(10,7,7), vec(3), x(3)
   integer :: i,j,k,m
   logical :: failed
   call init(env)
   call get_gxtb_element(env,58,el)
   do i=1,4
      call contract_gxtb_shell(env,el%shell(i),1.0_wp,0.35_wp,a)
      vec=0.0_wp
      call gxtb_shell_pair(env,a,a,vec,v)
      do m=1,2*i-1
         v(1,m,m)=v(1,m,m)-1.0_wp
      end do
      call check(error,maxval(abs(v(1,:,:)))<1.e-12_wp)
      if (allocated(error)) return
      do j=1,4
         call contract_gxtb_shell(env,el%shell(j),1.0_wp,-0.4_wp,b)
         vec=[0.4_wp,-0.6_wp,1.5_wp]
         call gxtb_shell_pair(env,a,b,vec,v)
         call gxtb_shell_pair(env,b,a,-vec,rev)
         call check(error,maxval(abs(v(1,:,:)-transpose(rev(1,:,:))))<1.e-12_wp)
         if (allocated(error)) return
         do k=1,3
            call check(error,maxval(abs(v(k+1,:,:)+vec(k)*v(1,:,:)-transpose(rev(k+1,:,:))))<1.e-12_wp)
            if (allocated(error)) return
         end do
      end do
   end do
   ! On an x-axis bond an s-p overlap must couple only to m=+1 (px).
   call contract_gxtb_shell(env,el%shell(1),1.0_wp,0.0_wp,a)
   call contract_gxtb_shell(env,el%shell(2),1.0_wp,0.0_wp,b)
   x=[1.0_wp,0.0_wp,0.0_wp]
   call gxtb_shell_pair(env,a,b,x,v)
   call env%check(failed)
   call check(error,.not.failed.and.abs(v(1,1,3))>1.e-5_wp.and.all(v(1,1,:2)==0.0_wp))
end subroutine

subroutine screening(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(gxtb_cgto) :: a
   real(wp) :: v(10,7,7),g(10,7,7,3),di(10,7,7),dj(10,7,7)
   logical :: failed
   call init(env)
   a%nprim=1
   a%alpha(1)=2.0_wp
   a%coeff(1)=1.0_wp
   a%dc(1)=0.5_wp
   ! For equal exponents of 2 the primitive screening exponent is R^2.
   call gxtb_shell_pair(env,a,a,[5.0_wp,0.0_wp,0.0_wp],v,g,di,dj)
   call check(error,v(1,1,1)>0.0_wp.and.di(1,1,1)>0.0_wp)
   if (allocated(error)) return
   call gxtb_shell_pair(env,a,a,[5.000001_wp,0.0_wp,0.0_wp],v,g,di,dj)
   call env%check(failed)
   call check(error,.not.failed.and.all(v==0.0_wp).and.all(g==0.0_wp).and.all(di==0.0_wp).and.all(dj==0.0_wp))
   if (allocated(error)) return
   a%alpha(1)=0.0_wp
   call gxtb_shell_pair(env,a,a,[0.0_wp,0.0_wp,0.0_wp],v)
   call env%check(failed)
   call check(error,failed)
end subroutine
end module test_gxtb_integrals
