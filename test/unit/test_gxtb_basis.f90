! SPDX-License-Identifier: LGPL-3.0-or-later
!> q-vSZP normalization, effective charge response, and molecular indexing.
module test_gxtb_basis
   use ieee_arithmetic, only : ieee_value, ieee_quiet_nan, ieee_is_finite
   use testdrive, only : new_unittest, unittest_type, error_type, check
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment, init
   use xtb_gxtb_parameters, only : get_gxtb_element, gxtb_element
   use xtb_gxtb_basis, only : gxtb_cgto, gxtb_basis, contract_gxtb_shell, build_gxtb_basis
   implicit none
   private
   public :: collect_gxtb_basis
contains
!> Register independent q-vSZP checks.
subroutine collect_gxtb_basis(testsuite)
   type(unittest_type), allocatable, intent(out) :: testsuite(:)
   testsuite = [new_unittest('contraction', contraction), new_unittest('layout', layout), &
      & new_unittest('invalid-input', invalid_input)]
end subroutine

subroutine contraction(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(gxtb_element) :: el
   type(gxtb_cgto) :: g, plus, minus
   real(wp), parameter :: h=1.e-4_wp, charges(*)=[-0.4_wp,0.0_wp,0.35_wp]
   real(wp) :: scale, q, worst, term, norm, ab
   integer :: z, k, m, t, i, j, l
   logical :: failed
   call init(env)
   worst = 0.0_wp
   do z=1,103
      call get_gxtb_element(env,z,el)
      do k=1,el%nshell
         do m=1,2
            scale = merge(1.0_wp,el%shell(k)%h0_scale,m==1)
            do t=1,size(charges)
               q=charges(t)
               call contract_gxtb_shell(env,el%shell(k),scale,q,g)
               call contract_gxtb_shell(env,el%shell(k),scale,q+h,plus)
               call contract_gxtb_shell(env,el%shell(k),scale,q-h,minus)
               call env%check(failed)
               call check(error,.not.failed .and. all(ieee_is_finite(g%dc)))
               if (allocated(error)) return
               worst=max(worst,maxval(abs((plus%coeff-minus%coeff)/(2*h)-g%dc)))
               ! Direct integral of the contracted x^l component squared.
               norm=0.0_wp
               do i=1,g%nprim
                  do j=1,g%nprim
                     ab=g%alpha(i)+g%alpha(j)
                     term=(acos(-1.0_wp)/ab)**1.5_wp
                     do l=1,g%l
                        term=term*(2*l-1)/(2*ab)
                     end do
                     norm=norm+term*g%coeff(i)*g%coeff(j)
                  end do
               end do
               call check(error,norm,1.0_wp,thr=1.e-11_wp)
               if (allocated(error)) return
               if (z==1.and.m==1.and.t==1) then
                  call check(error,g%coeff(1),0.018747886133445902_wp,thr=1.e-14_wp)
                  if (allocated(error)) return
                  call check(error,g%dc(1),0.01996993011061363_wp,thr=1.e-14_wp)
                  if (allocated(error)) return
               end if
            end do
         end do
      end do
   end do
   call check(error,worst<1.e-7_wp)
end subroutine

subroutine layout(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(gxtb_basis) :: b, bp, bm
   integer, parameter :: at(*)=[1,8,58]
   real(wp), parameter :: q(*)=[0.1_wp,-0.3_wp,0.2_wp], cn(*)=[0.5_wp,1.9_wp,2.5_wp], h=1.e-5_wp
   logical :: failed
   call init(env)
   call build_gxtb_basis(env,at,q,cn,b)
   call env%check(failed)
   call check(error,.not.failed .and. b%nat==3 .and. b%nsh==7 .and. b%nao==21)
   if (allocated(error)) return
   call check(error,all(b%first_shell==[1,2,4,8]).and.all(b%first_ao==[1,2,3,6,7,10,15,22]))
   if (allocated(error)) return
   call check(error,all(b%ao_shell(15:21)==7).and.all(b%shell_atom(4:7)==3))
   if (allocated(error)) return
   call build_gxtb_basis(env,at,q+h,cn,bp)
   call build_gxtb_basis(env,at,q-h,cn,bm)
   call check(error,maxval(abs((bp%q_scf%value-bm%q_scf%value)/(2*h)-b%q_scf%dq))<1.e-9_wp)
   if (allocated(error)) return
   call check(error,maxval(abs((bp%q_h0%value-bm%q_h0%value)/(2*h)-b%q_h0%dq))<1.e-9_wp)
   if (allocated(error)) return
   call build_gxtb_basis(env,at,q,cn+h,bp)
   call build_gxtb_basis(env,at,q,cn-h,bm)
   call check(error,maxval(abs((bp%q_scf%value-bm%q_scf%value)/(2*h)-b%q_scf%dcn))<1.e-9_wp)
   if (allocated(error)) return
   call check(error,maxval(abs((bp%q_h0%value-bm%q_h0%value)/(2*h)-b%q_h0%dcn))<1.e-9_wp)
   if (allocated(error)) return
   call build_gxtb_basis(env,[87],[0.0_wp],[0.0_wp],b)
   call check(error,b%cutoff==40.0_wp .and. b%q_scf(1)%value==0.0_wp .and. ieee_is_finite(b%q_scf(1)%dcn))
   if (allocated(error)) return
   call build_gxtb_basis(env,[1],[0.0_wp],[0.0_wp],b)
   call check(error,b%cutoff,sqrt(50.0_wp/0.0690581086_wp),thr=1.e-12_wp)
end subroutine

subroutine invalid_input(error)
   type(error_type), allocatable, intent(out) :: error
   type(gxtb_basis) :: b
   logical :: failed
   integer :: i
   do i=1,4
      block
         type(TEnvironment) :: env
         call init(env)
         select case(i)
         case(1)
            call build_gxtb_basis(env,[104],[0.0_wp],[0.0_wp],b)
         case(2)
            call build_gxtb_basis(env,[1],[0.0_wp],[-1.0_wp],b)
         case(3)
            call build_gxtb_basis(env,[1],[ieee_value(0.0_wp,ieee_quiet_nan)],[0.0_wp],b)
         case(4)
            call build_gxtb_basis(env,[1,8],[0.0_wp],[0.0_wp],b)
         end select
         call env%check(failed)
         call check(error,failed .and. b%nao==0)
         if (allocated(error)) return
      end block
   end do
end subroutine
end module test_gxtb_basis
