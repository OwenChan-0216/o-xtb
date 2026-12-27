! SPDX-License-Identifier: LGPL-3.0-or-later
!> Probe the analytic g-xTB Fock response against independent fixed-density differences.
program gxtb_kernel_probe
   use ieee_arithmetic, only : ieee_is_finite, ieee_value, ieee_quiet_nan
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment, init
   use xtb_gxtb_fixed, only : fixed_geometry, prepare_fixed, evaluate_fixed, fixed_kernel, apply_gxtb_kernel
   implicit none
   integer, parameter :: ncase=3
   integer :: icase
   real(wp) :: coverage(16)
   coverage=0._wp

   do icase=1,ncase
      call check_case(icase)
   end do
   call require(minval(coverage([1,2,3,4,5,6,7,11,13,14,15,16]))>1.e-12_wp,'inactive Fock slot')
   write(*,'(a)') 'gxtb-kernel-probe: PASS'
contains

subroutine check_case(which)
   integer, intent(in) :: which
   type(TEnvironment) :: env
   type(fixed_geometry) :: state
   integer, allocatable :: z(:)
   real(wp), allocatable :: xyz(:,:),p(:,:),m(:,:),dp(:,:),dm(:,:),dp2(:,:),dm2(:,:)
   real(wp), allocatable :: f0(:,:,:),fplus(:,:,:),fminus(:,:,:),analytic(:,:,:),linear(:,:,:),zero(:,:,:)
   real(wp), allocatable :: density(:,:,:),delta(:,:,:),spin_df(:,:,:)
   real(wp) :: charge,core,h,err,scale,previous_error,energies(14)
   integer :: nao,i,j,k,step_index
   logical :: failed
   real(wp), parameter :: steps(3)=[2.0e-3_wp,1.0e-3_wp,5.0e-4_wp]
   real(wp), parameter :: atol=2.0e-10_wp, rtol=2.0e-8_wp

   call init(env)
   call molecule(which,z,xyz,charge)
   call prepare_fixed(env,z,xyz,charge,state,nao,core)
   call env%check(failed)
   call require(.not.failed.and.nao>0,'prepare_fixed failed')
   if (failed.or.nao<=0) return

   allocate(p(nao,nao),m(nao,nao),dp(nao,nao),dm(nao,nao),dp2(nao,nao),dm2(nao,nao))
   do j=1,nao
      do i=1,j
         p(i,j)=0.012_wp*real(mod(7*i+3*j,13)-6,wp)
         m(i,j)=0.004_wp*real(mod(5*i+11*j,9)-4,wp)
         dp(i,j)=0.003_wp*real(mod(3*i+7*j,11)-5,wp)
         dm(i,j)=0.002_wp*real(mod(13*i+2*j,7)-3,wp)
         dp2(i,j)=0.0015_wp*real(mod(9*i+5*j,13)-6,wp)
         dm2(i,j)=0.001_wp*real(mod(4*i+3*j,9)-4,wp)
         p(j,i)=p(i,j); m(j,i)=m(i,j)
         dp(j,i)=dp(i,j); dm(j,i)=dm(i,j)
         dp2(j,i)=dp2(i,j); dm2(j,i)=dm2(i,j)
      end do
   end do

   call evaluate_fixed(env,state,p,m,energies,f0)
   call env%check(failed)
   call require(.not.failed.and.allocated(f0),'evaluate_fixed failed for base density')
   if (failed.or..not.allocated(f0)) return
   call fixed_kernel(env,state,p,m,dp,dm,analytic)
   call env%check(failed)
   call require(.not.failed.and.allocated(analytic),'fixed_kernel failed for valid inputs')
   if (failed.or..not.allocated(analytic)) return
   call require(all(shape(analytic)==[nao,nao,16]),'fixed_kernel returned wrong shape')
   if (any(shape(analytic)/=[nao,nao,16])) return
   call require(all(ieee_is_finite(analytic)),'fixed_kernel returned nonfinite values')
   call require(maxval(abs(analytic-transpose_slots(analytic)))<2.0e-11_wp, &
      & 'fixed_kernel response is not symmetric')

   ! Every advertised Fock slot is checked, including terms whose response is identically zero.
   do step_index=1,size(steps)
      h=steps(step_index)
      call evaluate_fixed(env,state,p+h*dp,m+h*dm,energies,fplus)
      call env%check(failed)
      call require(.not.failed,'positive density displacement failed')
      if (failed) return
      call evaluate_fixed(env,state,p-h*dp,m-h*dm,energies,fminus)
      call env%check(failed)
      call require(.not.failed,'negative density displacement failed')
      if (failed) return
      err=maxval(abs((fplus-fminus)/(2.0_wp*h)-analytic))
      scale=maxval(abs(analytic))
      call require(err<=atol+rtol*scale,'central difference disagrees with fixed_kernel')
      if (step_index>1) then
         call require(err<=previous_error*1.05_wp+5.0e-10_wp, &
            & 'finite-difference error did not stabilize over step sizes')
      end if
      previous_error=err
      deallocate(fplus,fminus)
   end do

   ! Directional linearity and the exact zero-direction response.
   call fixed_kernel(env,state,p,m,dp2,dm2,linear)
   call env%check(failed)
   call require(.not.failed.and.allocated(linear),'second fixed_kernel direction failed')
   if (failed.or..not.allocated(linear)) return
   call fixed_kernel(env,state,p,m,dp+dp2,dm+dm2,zero)
   call env%check(failed)
   call require(.not.failed.and.allocated(zero),'combined fixed_kernel direction failed')
   if (failed.or..not.allocated(zero)) return
   call require(maxval(abs(zero-analytic-linear))<2.0e-10_wp,'fixed_kernel is not linear in direction')
   call fixed_kernel(env,state,p,m,0.0_wp*dp,0.0_wp*dm,zero)
   call env%check(failed)
   call require(.not.failed.and.allocated(zero),'zero-direction fixed_kernel call failed')
   if (failed.or..not.allocated(zero)) return
   call require(maxval(abs(zero))<1.0e-14_wp,'zero direction has nonzero response')
   call require(maxval(abs(analytic(:,:,8:10)))<1.0e-14_wp.and.maxval(abs(analytic(:,:,12)))<1.0e-14_wp, &
      & 'density-independent slots have a nonzero kernel response')
   do i=1,16
      coverage(i)=max(coverage(i),maxval(abs(analytic(:,:,i))))
   end do

   ! Spin-resolved API: two channel inputs must combine as total and magnetisation
   ! perturbations. Compare against fixed_kernel, not against internal kernel algebra.
   allocate(density(nao,nao,2),delta(nao,nao,2),spin_df(nao,nao,2))
   density(:,:,1)=0.5_wp*(p+m); density(:,:,2)=0.5_wp*(p-m)
   delta(:,:,1)=0.5_wp*(dp+dm); delta(:,:,2)=0.5_wp*(dp-dm)
   call apply_gxtb_kernel(env,state,density,delta,spin_df)
   call env%check(failed)
   call require(.not.failed,'apply_gxtb_kernel failed for valid spin inputs')
   if (failed) return
   call require(all(shape(spin_df)==[nao,nao,2]),'apply_gxtb_kernel returned wrong shape')
   if (any(shape(spin_df)/=[nao,nao,2])) return
   call require(maxval(abs(spin_df(:,:,1)-sum(analytic(:,:,1:6),dim=3) &
      & -sum(analytic(:,:,8:14),dim=3)-analytic(:,:,7)-analytic(:,:,15)-analytic(:,:,16)))<2.0e-10_wp, &
      & 'alpha response does not match fixed_kernel slots')
   call require(maxval(abs(spin_df(:,:,2)-sum(analytic(:,:,1:6),dim=3) &
      & -sum(analytic(:,:,8:14),dim=3)+analytic(:,:,7)+analytic(:,:,15)+analytic(:,:,16)))<2.0e-10_wp, &
      & 'beta response does not match fixed_kernel slots')
   call require(all(ieee_is_finite(spin_df)),'apply_gxtb_kernel returned nonfinite values')
   write(*,'(a,i0,a,es11.3)') 'case ',which,' max directional error ',previous_error

   ! A bad shape and a NaN direction must be rejected without returning an output tensor.
   call fixed_kernel(env,state,p(:nao-1,:),m,dp,dm,zero)
   call env%check(failed)
   call require(failed.and..not.allocated(zero),'fixed_kernel accepted a malformed density shape')
   call init(env)
   dp(1,1)=ieee_value(0.0_wp,ieee_quiet_nan)
   call fixed_kernel(env,state,p,m,dp,dm,zero)
   call env%check(failed)
   call require(failed.and..not.allocated(zero),'fixed_kernel accepted a NaN perturbation')
end subroutine

subroutine molecule(which,z,xyz,charge)
   integer, intent(in) :: which
   integer, allocatable, intent(out) :: z(:)
   real(wp), allocatable, intent(out) :: xyz(:,:)
   real(wp), intent(out) :: charge
   select case(which)
   case(1) ! Bent H2O, synthetic total and spin densities.
      z=[8,1,1]
      allocate(xyz(3,3))
      xyz(:,1)=[0.0_wp,0.0_wp,0.0_wp]
      xyz(:,2)=[1.43_wp,1.10_wp,0.0_wp]
      xyz(:,3)=[-1.43_wp,1.10_wp,0.0_wp]
      charge=0.0_wp
   case(2) ! O2, synthetic total and spin densities.
      z=[8,8]
      allocate(xyz(3,2))
      xyz(:,1)=[0.0_wp,0.0_wp,0.0_wp]
      xyz(:,2)=[2.28_wp,0.0_wp,0.0_wp]
      charge=0.0_wp
   case default ! H-C-N-O, three distinct heavy elements plus hydrogen.
      z=[1,6,7,8]
      allocate(xyz(3,4))
      xyz(:,1)=[-1.90_wp,0.15_wp,0.10_wp]
      xyz(:,2)=[-0.50_wp,0.00_wp,0.00_wp]
      xyz(:,3)=[0.75_wp,0.18_wp,-0.08_wp]
      xyz(:,4)=[2.05_wp,-0.10_wp,0.12_wp]
      charge=0.0_wp
   end select
end subroutine

subroutine require(condition,message)
   logical, intent(in) :: condition
   character(len=*), intent(in) :: message
   if (.not.condition) then
      block
         type(TEnvironment) :: failure
         call init(failure)
         call failure%error(message,'gxtb-kernel-probe')
         call failure%checkpoint('g-xTB kernel regression failed')
      end block
   end if
end subroutine

function transpose_slots(a) result(b)
   real(wp), intent(in) :: a(:,:,:)
   real(wp) :: b(size(a,2),size(a,1),size(a,3))
   integer :: k
   do k=1,size(a,3)
      b(:,:,k)=transpose(a(:,:,k))
   end do
end function

end program gxtb_kernel_probe
