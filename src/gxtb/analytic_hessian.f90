! SPDX-License-Identifier: LGPL-3.0-or-later
!> Molecular g-xTB 2.0.1 analytic Hessian assembly, following axtb 296b286
!> crates/gxtb/src/{analytic,hessian}.rs. The explicit curvature contains
!> local four-point stencils (see README); no displaced SCF or total gradient.
module xtb_gxtb_analytic_hessian
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_blas, only : mctc_gemm
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_fixed, only : fixed_geometry,prepare_fixed
   use xtb_gxtb_scf, only : scf_result,validate_response_reference
   use xtb_gxtb_tangent, only : tangent_geometry,prepare_tangent,apply_tangent
   use xtb_gxtb_response, only : response_result,solve_gxtb_response
   use xtb_gxtb_explicit, only : explicit_mixed,response_cross,explicit_workspace
   use xtb_gxtb_dipole_response, only : dipole_response
   use xtb_gxtb_profile, only : profile_context,profile_scope,profile_start,profile_stop,profile_count
   implicit none
   private
   public :: analytic_hessian_result,run_gxtb_analytic_hessian

   !> Raw Cartesian curvature and its two contributions (Eh/bohr**2),
   !> dipole derivatives (e), maximum antisymmetric difference and CG trace.
   type :: analytic_hessian_result
      logical :: converged=.false.
      real(wp) :: asymmetry=0._wp
      real(wp), allocatable :: hessian(:,:),explicit_part(:,:),response_part(:,:)
      real(wp), allocatable :: dipole_derivatives(:,:),residual(:)
      integer, allocatable :: iterations(:)
   end type
contains

!> Assemble H_xy = L_xy|P,W + Tr(F_x P_y) - Tr(S_x W_y), with positive W.
!> Supply one stationary full-orbital reference. The optional controls are
!> the relative residual tolerance and iteration limit of each CPKS solve.
!> Columns x1,y1,z1,...; no symmetry averaging, projection or mass weighting.
subroutine run_gxtb_analytic_hessian(env,ref,result,tol,max_iter,profile)
   type(TEnvironment), intent(inout) :: env
   type(scf_result), intent(in) :: ref
   type(analytic_hessian_result), intent(out) :: result
   real(wp), optional, intent(in) :: tol
   integer, optional, intent(in) :: max_iter
   type(profile_context), optional, target, intent(inout) :: profile
   type(profile_scope) :: scope
   type(fixed_geometry) :: state
   type(tangent_geometry) :: tangent
   type(response_result) :: response(3)
   real(wp), allocatable :: p(:,:),m(:,:),w(:,:,:),tmp(:,:),fy(:,:,:),sx(:,:),parts(:,:,:)
   real(wp), allocatable :: dx(:,:),dy(:,:),fixed(:,:),cross(:,:),dip(:,:),residual(:),h(:,:)
   integer, allocatable :: iterations(:)
   real(wp) :: core,threshold,terms(8)
   integer :: n,ns,n3,i,j,k,a,s
   logical :: failed
   if (.not.ref%converged.or..not.allocated(ref%atoms).or..not.allocated(ref%coordinates)) then
      call env%error('Missing converged molecular reference','run_gxtb_analytic_hessian'); return
   end if
   threshold=1.e-11_wp
   if (present(tol)) threshold=tol
   associate(z=>ref%atoms,xyz=>ref%coordinates)
      call profile_start(profile,scope,'analytic.reference_setup')
      call prepare_fixed(env,z,xyz,ref%charge,state,n,core)
      call env%check(failed); if (failed) return
      call validate_response_reference(env,state,ref,ref%temperature)
      call env%check(failed); if (failed) return
      call profile_stop(scope)
      call profile_start(profile,scope,'analytic.nuclear_tangent_setup')
      call prepare_tangent(env,z,xyz,ref%charge,tangent)
      call env%check(failed); if (failed) return
      call profile_stop(scope)
      ns=size(ref%density,3); n3=3*size(z)
      allocate(m(n,n),w(n,n,ns),tmp(n,n),fy(n,n,ns),dx(3,size(z)),dy(3,size(z)))
      allocate(fixed(n3,n3),cross(n3,n3),dip(3,n3),iterations(n3),residual(n3))
      p=sum(ref%density,dim=3); m=0._wp
      if (ns==2) m=ref%density(:,:,1)-ref%density(:,:,2)
      do s=1,ns
         do j=1,n
            tmp(:,j)=ref%coeff(:,j,s)*ref%eps(j,s)*ref%occupations(j,s,ref%iterations)
         end do
         call mctc_gemm(tmp,ref%coeff(:,:,s),w(:,:,s),transb='T')
      end do
      ! Bound AO storage by retaining responses for just one atom. Each
      ! row perturbation then serves three different response columns.
      do a=1,size(z)
         do j=1,3
            k=3*(a-1)+j
            dy=0._wp; dy(j,a)=1._wp
            call profile_start(profile,scope,'analytic.nuclear_tangent')
            call apply_tangent(env,tangent,p,m,dy,sx,parts)
            call env%check(failed); if (failed) return
            fy(:,:,1)=sum(parts(:,:,:6),dim=3)+sum(parts(:,:,8:14),dim=3)
            if (ns==2) then
               tmp=parts(:,:,7)+parts(:,:,15)+parts(:,:,16)
               fy(:,:,2)=fy(:,:,1)-tmp
               fy(:,:,1)=fy(:,:,1)+tmp
            end if
            call profile_stop(scope)
            deallocate(parts)
            call profile_count(profile,'response_columns',1)
            call solve_gxtb_response(env,state,ref,ref%temperature,fy,sx,response(j),threshold,max_iter,profile)
            call env%check(failed); if (failed) return
            deallocate(response(j)%df)
            iterations(k)=response(j)%iterations; residual(k)=response(j)%residual
            call profile_start(profile,scope,'analytic.dipole_response')
            call dipole_response(env,z,xyz,ref%charge,ref%density,response(j)%dp,dy,dip(:,k))
            call profile_stop(scope)
            call env%check(failed); if (failed) return
         end do
         do i=1,n3
            dx=0._wp; dx(mod(i-1,3)+1,(i-1)/3+1)=1._wp
            call profile_start(profile,scope,'analytic.nuclear_tangent')
            call apply_tangent(env,tangent,p,m,dx,sx,parts)
            call profile_stop(scope)
            call env%check(failed); if (failed) return
            do j=1,3
               k=3*(a-1)+j
               call profile_start(profile,scope,'analytic.response_cross')
               call response_cross(env,parts,sx,response(j)%dp,response(j)%dw,cross(i,k))
               call profile_stop(scope)
               call env%check(failed); if (failed) return
            end do
         end do
         ! Traverse explicit curvature by column, separately from the response
         ! contraction. Reuse the four displaced integral sets for all rows;
         ! release the workspace before starting the next direction.
         do j=1,3
            block
               type(explicit_workspace) :: column
               k=3*(a-1)+j
               dy=0._wp; dy(j,a)=1._wp
               do i=1,n3
                  dx=0._wp; dx(mod(i-1,3)+1,(i-1)/3+1)=1._wp
                  call explicit_mixed(env,z,xyz,ref%charge,ref%density,w,dx,dy,terms,profile,column)
                  call profile_count(profile,'ordered_pairs',1)
                  call env%check(failed); if (failed) return
                  fixed(i,k)=sum(terms)
               end do
            end block
         end do
      end do
   end associate
   h=fixed+cross
   if (.not.all(ieee_is_finite(h)).or..not.all(ieee_is_finite(dip))) then
      call env%error('Nonfinite analytic Hessian or dipole derivative','run_gxtb_analytic_hessian'); return
   end if
   result%asymmetry=maxval(abs(h-transpose(h)))
   call move_alloc(h,result%hessian)
   call move_alloc(fixed,result%explicit_part)
   call move_alloc(cross,result%response_part)
   call move_alloc(dip,result%dipole_derivatives)
   call move_alloc(iterations,result%iterations)
   call move_alloc(residual,result%residual)
   result%converged=.true.
end subroutine
end module xtb_gxtb_analytic_hessian
