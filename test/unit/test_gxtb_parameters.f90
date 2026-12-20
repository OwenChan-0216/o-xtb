! SPDX-License-Identifier: LGPL-3.0-or-later
!> Data layout and reference checks for g-xTB 2.0.1, axtb 296b286.
module test_gxtb_parameters
   use testdrive, only : new_unittest, unittest_type, error_type, check
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment, init
   use xtb_gxtb_parameters, only : gxtb_element, get_gxtb_element, gxtb_max_z, gxtb_max_shells, gxtb_max_prim
   use xtb_gxtb_basis_data, only : first_shell, first_primitive, angular, alpha, c0, c1
   use xtb_gxtb_v201, only : nshell, ref_occ, h0_exp_scale
   implicit none
   private
   public :: collect_gxtb_parameters
contains

!> Register tests; no external parameter directory or Rust executable is required.
subroutine collect_gxtb_parameters(testsuite)
   type(unittest_type), allocatable, intent(out) :: testsuite(:)
   testsuite = [new_unittest('all-elements', test_elements), &
      & new_unittest('reference-layout', test_layout), new_unittest('invalid-z', test_invalid)]
end subroutine

subroutine test_elements(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(gxtb_element) :: elem
   integer :: z, i, s, p, n, counts(0:3), nao
   logical :: failed
   call init(env)
   call check(error, gxtb_max_z==103 .and. gxtb_max_shells==4 .and. gxtb_max_prim==9)
   if (allocated(error)) return
   counts = 0
   s = 1
   p = 1
   do z = 1, gxtb_max_z
      call get_gxtb_element(env, z, elem)
      call env%check(failed)
      call check(error, .not.failed .and. elem%z==z .and. elem%nshell==nshell(z) .and. first_shell(z)==s)
      if (allocated(error)) return
      nao = 0
      do i = 1, elem%nshell
         associate(sh => elem%shell(i))
            n = sh%nprim
            call check(error, sh%l==i-1 .and. angular(s)==sh%l .and. first_primitive(s)==p &
               & .and. n>=1 .and. n<=9 .and. p+n-1<=size(alpha))
            if (allocated(error)) return
            call check(error, all(sh%alpha(:n)>0.0_wp) .and. sh%h0_scale>0.0_wp &
               & .and. sh%occupation==ref_occ(i,z) .and. sh%h0_scale==h0_exp_scale(i,z))
            if (allocated(error)) return
            call check(error, all(sh%alpha(:n)==alpha(p:p+n-1)) .and. all(sh%c0(:n)==c0(p:p+n-1)) &
               & .and. all(sh%c1(:n)==c1(p:p+n-1)) .and. all(sh%alpha(n+1:)==0.0_wp))
            if (allocated(error)) return
            counts(sh%l) = counts(sh%l)+1
            nao = nao+2*sh%l+1
            s = s+1
            p = p+n
         end associate
      end do
      call check(error, elem%nao==nao .and. all(elem%shell(elem%nshell+1:)%nprim==0))
      if (allocated(error)) return
   end do
   call check(error, all(counts==[103,101,85,29]) .and. s==319 .and. p==1599 &
      & .and. s==first_shell(104) .and. p==first_primitive(319))
end subroutine

subroutine test_layout(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(gxtb_element) :: elem
   integer :: n
   call init(env)
   ! Pin asymmetric rows and endpoints independently of the flattened arrays.
   call get_gxtb_element(env, 103, elem)
   n = elem%shell(4)%nprim
   call check(error, elem%nao==16 .and. n>0 .and. elem%shell(4)%occupation==14.0_wp)
   if (allocated(error)) return
   call check(error, elem%shell(4)%c1(n), -0.018259757507_wp, thr=1.e-15_wp)
   if (allocated(error)) return
   call get_gxtb_element(env, 1, elem)
   call check(error, elem%nao==1 .and. elem%shell(1)%nprim==8 .and. all(elem%shell(2:)%nprim==0))
   if (allocated(error)) return
   call check(error, elem%shell(1)%alpha(1), 337.0050122185_wp, thr=1.e-12_wp)
   if (allocated(error)) return
   call get_gxtb_element(env, 8, elem)
   call check(error, maxval(abs(elem%scf_weights - &
      & [1.0_wp,0.0118176989_wp,0.3137107221_wp,0.1795566137_wp]))<1.e-14_wp)
   if (allocated(error)) return
   call check(error, maxval(abs(elem%h0_weights - &
      & [0.776861648_wp,0.0118176989_wp,0.1734468897676697_wp,-0.13240985814388842_wp]))<1.e-14_wp)
   if (allocated(error)) return
   call check(error, elem%shell(2)%occupation, 4.32696963045594_wp, thr=1.e-14_wp)
   if (allocated(error)) return
   call get_gxtb_element(env, 58, elem)
   call check(error, elem%shell(4)%h0_scale, 1.663536304_wp, thr=1.e-14_wp)
end subroutine

subroutine test_invalid(error)
   type(error_type), allocatable, intent(out) :: error
   integer, parameter :: invalid(*) = [-1,0,104,118]
   integer :: i
   type(gxtb_element) :: elem
   logical :: failed
   do i = 1, size(invalid)
      block
         type(TEnvironment) :: env
         call init(env)
         call get_gxtb_element(env, 58, elem)
         call get_gxtb_element(env, invalid(i), elem)
         call env%check(failed)
         call check(error, failed .and. elem%z==0 .and. elem%nshell==0 .and. elem%nao==0)
         if (allocated(error)) return
      end block
   end do
end subroutine
end module test_gxtb_parameters
