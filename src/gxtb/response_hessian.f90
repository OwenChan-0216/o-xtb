! SPDX-License-Identifier: LGPL-3.0-or-later
!> g-xTB 2.0.1 response Hessian. Adapted from axtb 296b286
!> crates/gxtb/src/hessian.rs::response_columns with analytic Fock and
!> overlap perturbations. Only the final gradient functional is differenced.
module xtb_gxtb_response_hessian
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_blas, only : mctc_gemm
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_fixed, only : fixed_geometry,prepare_fixed
   use xtb_gxtb_scf, only : scf_result,validate_response_reference
   use xtb_gxtb_response, only : response_result,solve_gxtb_response
   use xtb_gxtb_tangent, only : tangent_geometry,prepare_tangent,apply_tangent
   use xtb_gxtb_gradient, only : gradient_functional
   use xtb_gxtb_profile, only : profile_context,profile_scope,profile_start,profile_stop,profile_count
   implicit none
   private
   public :: response_hessian_result,run_gxtb_response_hessian

   !> Raw unprojected columns (Eh/bohr**2), dipole derivatives (e) and
   !> per-column solver diagnostics. No output arrays survive a failed column.
   type :: response_hessian_result
      logical :: converged=.false.
      real(wp) :: asymmetry=0.0_wp
      real(wp), allocatable :: hessian(:,:),dipole_derivatives(:,:),residual(:)
      integer, allocatable :: iterations(:)
   end type
contains

!> Differentiate one stationary molecular reference, without displaced SCFs.
!> step (bohr) controls the O(step**2) extrapolated-gradient stencil only.
!> Cartesian order is x1,y1,z1,... . Neither masses nor constraints are applied.
subroutine run_gxtb_response_hessian(env,ref,step,result,tol,max_iter,profile)
   type(TEnvironment), intent(inout) :: env
   type(scf_result), intent(in) :: ref
   real(wp), intent(in) :: step
   type(response_hessian_result), intent(out) :: result
   real(wp), optional, intent(in) :: tol
   integer, optional, intent(in) :: max_iter
   type(profile_context), optional, target, intent(inout) :: profile
   type(profile_scope) :: scope
   type(fixed_geometry) :: state
   type(tangent_geometry) :: tangent
   type(response_result) :: response
   real(wp), allocatable :: dx(:,:),ds(:,:),parts(:,:,:),fy(:,:,:),p(:,:),m(:,:),w(:,:,:),tmp(:,:)
   real(wp), allocatable :: gp(:,:),gm(:,:),h(:,:),dip(:,:),residual(:)
   integer, allocatable :: iterations(:)
   real(wp) :: core,mp(3),mm(3),threshold
   integer :: n,ns,n3,s,j,k,a,i
   logical :: failed
   if (.not.ieee_is_finite(step).or..not.ref%converged.or..not.allocated(ref%atoms).or. &
      & .not.allocated(ref%coordinates)) then
      call env%error('Missing g-xTB SCF reference or nonfinite step','run_gxtb_response_hessian')
      return
   end if
   if (step<=0.0_wp.or..not.ieee_is_finite(ref%charge).or..not.all(ieee_is_finite(ref%coordinates))) then
      call env%error('Invalid response Hessian step or reference geometry','run_gxtb_response_hessian')
      return
   end if
   threshold=1.e-10_wp
   if (present(tol)) threshold=tol
   associate(z=>ref%atoms,xyz=>ref%coordinates)
      call prepare_fixed(env,z,xyz,ref%charge,state,n,core)
      call env%check(failed)
      if (failed) return
      call validate_response_reference(env,state,ref,ref%temperature)
      call env%check(failed)
      if (failed) return
      call profile_start(profile,scope,'response_hessian.nuclear_tangent_setup')
      call prepare_tangent(env,z,xyz,ref%charge,tangent)
      call env%check(failed)
      if (failed) return
      call profile_stop(scope)
      ns=size(ref%density,3); n3=3*size(z)
      allocate(dx(3,size(z)),m(n,n),w(n,n,ns),tmp(n,n),fy(n,n,ns),h(n3,n3),dip(3,n3),iterations(n3),residual(n3))
      p=sum(ref%density,dim=3); m=0.0_wp
      if (ns==2) m=ref%density(:,:,1)-ref%density(:,:,2)
      do s=1,ns
         do j=1,n
            tmp(:,j)=ref%coeff(:,j,s)*ref%eps(j,s)*ref%occupations(j,s,ref%iterations)
         end do
         call mctc_gemm(tmp,ref%coeff(:,:,s),w(:,:,s),transb='T')
      end do
      do k=1,n3
         a=(k-1)/3+1; i=mod(k-1,3)+1
         dx=0.0_wp; dx(i,a)=1.0_wp
         call profile_start(profile,scope,'response_hessian.nuclear_tangent')
         call apply_tangent(env,tangent,p,m,dx,ds,parts)
         call profile_stop(scope)
         call env%check(failed)
         if (failed) return
         fy(:,:,1)=sum(parts(:,:,:6),dim=3)+sum(parts(:,:,8:14),dim=3)
         if (ns==2) then
            tmp=parts(:,:,7)+parts(:,:,15)+parts(:,:,16)
            fy(:,:,2)=fy(:,:,1)-tmp
            fy(:,:,1)=fy(:,:,1)+tmp
         end if
         deallocate(parts)
         call profile_count(profile,'response_columns',1)
         call solve_gxtb_response(env,state,ref,ref%temperature,fy,ds,response,threshold,max_iter,profile)
         call env%check(failed)
         if (failed) return
         iterations(k)=response%iterations; residual(k)=response%residual
         call profile_start(profile,scope,'response_hessian.gradient_stencil')
         call gradient_functional(env,z,xyz+step*dx,ref%charge,ref%density+step*response%dp, &
            & w+step*response%dw,gp,mp)
         call env%check(failed)
         if (failed) return
         call gradient_functional(env,z,xyz-step*dx,ref%charge,ref%density-step*response%dp, &
            & w-step*response%dw,gm,mm)
         call env%check(failed)
         if (failed) return
         call profile_stop(scope)
         h(:,k)=reshape((gp-gm)/(2*step),[n3])
         dip(:,k)=(mp-mm)/(2*step)
      end do
   end associate
   if (.not.all(ieee_is_finite(h)).or..not.all(ieee_is_finite(dip))) then
      call env%error('Nonfinite g-xTB response Hessian or dipole derivative','run_gxtb_response_hessian')
      return
   end if
   result%asymmetry=maxval(abs(h-transpose(h)))
   call move_alloc(h,result%hessian)
   call move_alloc(dip,result%dipole_derivatives)
   call move_alloc(iterations,result%iterations)
   call move_alloc(residual,result%residual)
   result%converged=.true.
end subroutine
end module xtb_gxtb_response_hessian
