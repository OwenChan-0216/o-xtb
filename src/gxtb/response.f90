! SPDX-License-Identifier: LGPL-3.0-or-later
!> Matrix-free coupled-perturbed g-xTB response in atomic units.
!> Pair-space CG follows axtb gxtb::response at 296b286af94bc4f2276d087e8e681caad384ec82.
module xtb_gxtb_response
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment
   use xtb_mctc_blas, only : mctc_gemm
   use xtb_gxtb_fixed, only : fixed_geometry,apply_gxtb_kernel
   use xtb_gxtb_scf, only : scf_result,validate_response_reference
   use xtb_gxtb_profile, only : profile_context,profile_scope,profile_start,profile_stop,profile_count,profile_metric
   implicit none
   private
   public :: response_result,solve_gxtb_response
   real(wp), parameter :: kb=3.166808578545117e-6_wp
   real(wp), parameter :: degeneracy_tol=1.0e-10_wp
   !> One derivative of the spin densities (e), weighted densities (Eh)
   !> and total Fock matrices (Eh) per perturbation unit. Residual is relative.
   type :: response_result
      logical :: converged=.false.
      integer :: iterations=0
      real(wp) :: residual=huge(1.0_wp)
      real(wp), allocatable :: dp(:,:,:),dw(:,:,:),df(:,:,:)
   end type
contains
!> Solve one fixed-density AO perturbation using symmetric matrix-free pair CG.
!> fy and sy are first derivatives of the Fock and overlap in Eh and dimensionless units.
subroutine solve_gxtb_response(env,state,ref,temperature,fy,sy,result,tol,max_iter,profile)
   type(TEnvironment), intent(inout) :: env
   type(fixed_geometry), intent(in) :: state
   type(scf_result), intent(in) :: ref
   real(wp), intent(in) :: temperature,fy(:,:,:),sy(:,:)
   type(response_result), intent(out) :: result
   real(wp), intent(in), optional :: tol
   integer, intent(in), optional :: max_iter
   type(profile_context), optional, target, intent(inout) :: profile
   type(profile_scope) :: scope,scope_kernel,scope_total
   integer :: n,ns,s,p,q,it,limit
   real(wp) :: eps_tol,bnorm,rr,alpha,beta,rz,rznew,denom,kt,occmax,dfp,dfq,d1,d2,d3,mu_num,mu_den
   real(wp), allocatable :: d1m(:,:,:),d2m(:,:,:),d3m(:,:,:),h(:,:,:),x(:,:,:),r(:,:,:),z(:,:,:),ap(:,:,:)
   real(wp), allocatable :: dps(:,:,:),dpt(:,:,:),dft(:,:,:),dwt(:,:,:),kdp(:,:,:),rhs(:,:,:),mo(:,:),work(:,:),mof(:,:,:)
   logical :: failed
   call profile_start(profile,scope_total,'response.cpks_total')
   result%converged=.false.; result%iterations=0; result%residual=huge(1.0_wp)
   n=size(sy,1); ns=size(fy,3)
   eps_tol=1.0e-8_wp; if(present(tol)) eps_tol=tol
   limit=500; if(present(max_iter)) limit=max_iter
   if(n<1.or.size(sy,2)/=n.or.size(fy,1)/=n.or.size(fy,2)/=n.or.ns<1.or.ns>2) then
      call env%error('Invalid response perturbation shapes','solve_gxtb_response'); return
   end if
   if(.not.ieee_is_finite(temperature).or..not.ieee_is_finite(eps_tol)) then
      call env%error('Nonfinite response temperature or Krylov tolerance','solve_gxtb_response'); return
   end if
   if(temperature<0.0_wp.or.eps_tol<=0.0_wp.or.eps_tol>=1.0_wp.or.limit<1) then
      call env%error('Invalid response temperature or Krylov controls','solve_gxtb_response'); return
   end if
   if(.not.all(ieee_is_finite(fy)).or..not.all(ieee_is_finite(sy))) then
      call env%error('Nonfinite Fock or overlap perturbation','solve_gxtb_response'); return
   end if
   if(maxval(abs(fy-transpose3(fy)))>1.0e-9_wp.or.maxval(abs(sy-transpose(sy)))>1.0e-9_wp) then
      call env%error('Response perturbations must be symmetric','solve_gxtb_response'); return
   end if
   call validate_response_reference(env,state,ref,temperature)
   call env%check(failed); if(failed) return
   if(size(ref%coeff,1)/=n.or.size(ref%coeff,2)/=n.or.size(ref%coeff,3)/=ns.or. &
      & size(ref%eps,1)/=n.or.size(ref%eps,2)/=ns.or.size(ref%occupations,1)/=n.or. &
      & size(ref%occupations,2)/=ns.or.ref%iterations<1) then
      call env%error('Reference orbitals are not a complete matching spin basis','solve_gxtb_response'); return
   end if
   kt=temperature*kb; occmax=real(3-ns,wp)
   allocate(d1m(n,n,ns),d2m(n,n,ns),d3m(n,n,ns),h(n,n,ns),x(n,n,ns),r(n,n,ns),z(n,n,ns),ap(n,n,ns))
   allocate(dps(n,n,ns),dpt(n,n,ns),dft(n,n,ns),dwt(n,n,ns),kdp(n,n,ns),rhs(n,n,ns),mo(n,n),work(n,n),mof(n,n,ns))
   d1m=0.0_wp; d2m=0.0_wp; d3m=0.0_wp; h=0.0_wp
   do s=1,ns
      do q=1,n
         do p=1,n
            dfp=ref%occupations(p,s,ref%iterations); dfq=ref%occupations(q,s,ref%iterations)
            if(.not.ieee_is_finite(dfp).or..not.ieee_is_finite(dfq)) then
               call env%error('Nonfinite reference occupation','solve_gxtb_response'); return
            end if
            ! Stable divided differences (axtb response/occupation.rs::divided).
            ! Reference populations can leave a ~5e-11 electron deficit in
            ! one otherwise filled orbital of triplet oxygen. Keep the actual
            ! occupations but reject a genuine zero-T jump at a degeneracy.
            if(dfp==dfq.or.abs(ref%eps(p,s)-ref%eps(q,s))<degeneracy_tol) then
               d1=0.0_wp
               if(kt>0.0_wp) then
                  d1=-0.5_wp*(dfp*(1-dfp/occmax)+dfq*(1-dfq/occmax))/kt
               else if(abs(dfp-dfq)>1.e-8_wp) then
                  call env%error('Discontinuous occupation in a degenerate orbital cluster','solve_gxtb_response'); return
               end if
            else
               d1=(dfp-dfq)/(ref%eps(p,s)-ref%eps(q,s))
            end if
            d2=0.5_wp*((dfp+dfq)+(ref%eps(p,s)+ref%eps(q,s))*d1)
            d3=0.5_wp*((dfp+dfq)*(ref%eps(p,s)+ref%eps(q,s))+(ref%eps(p,s)**2+ref%eps(q,s)**2)*d1)
            d1m(p,q,s)=d1; d2m(p,q,s)=d2; d3m(p,q,s)=d3
            if(d1<0.0_wp) h(p,q,s)=sqrt(-d1)
         end do
      end do
   end do
   ! Overlap-driven density response, including finite-T fixed-electron-number projection.
   call profile_start(profile,scope,'response.mo_transforms')
   dps=0.0_wp
   do s=1,ns
      mu_num=0.0_wp; mu_den=0.0_wp
      call transform_to_mo(ref%coeff(:,:,s),sy,mo,work)
      if(kt>0.0_wp) then
         do p=1,n
            mu_num=mu_num+d1m(p,p,s)*ref%eps(p,s)*mo(p,p)
            mu_den=mu_den+d1m(p,p,s)
         end do
      end if
      mof(:,:,s)=mo
      mo=-d2m(:,:,s)*mo
      if(mu_den<0.0_wp) then
         do p=1,n
            mo(p,p)=mo(p,p)+d1m(p,p,s)*(mu_num/mu_den)
         end do
      end if
      call transform_from_mo(ref%coeff(:,:,s),mo,dps(:,:,s),work)
   end do
   call profile_stop(scope)
   call profile_start(profile,scope,'response.kernel')
   call apply_gxtb_kernel(env,state,ref%density,dps,kdp)
   call env%check(failed); if(failed) return
   call profile_stop(scope)
   call profile_start(profile,scope,'response.mo_transforms')
   dft=fy+kdp
   do s=1,ns
      ! A spin-wise energy zero lambda*S cannot change occupations at
      ! fixed particle number. Remove this gauge before C^T F C, where
      ! roundoff in C^T S C would turn a null RHS into a noisy CG solve.
      ! Keep the original perturbation for dF and dW below.
      alpha=dft(1,1,s)/ref%overlap(1,1)
      call transform_to_mo(ref%coeff(:,:,s),dft(:,:,s)-alpha*ref%overlap,mo,work)
      rhs(:,:,s)=h(:,:,s)*mo
      if(kt>0.0_wp) call project_diagonal(rhs(:,:,s),h(:,:,s))
   end do
   call profile_stop(scope)
   x=0.0_wp; r=rhs; z=r; bnorm=sqrt(sum(rhs*rhs))
   if(bnorm<=tiny(1.0_wp)) then
      result%converged=.true.; result%iterations=0; result%residual=0.0_wp
   else
      rz=sum(r*z)
      call profile_start(profile,scope,'response.cg_iterations')
      do it=1,limit
         call profile_start(profile,scope_kernel,'response.mo_transforms')
         dpt=0.0_wp
         do s=1,ns
            ! For h=sqrt(-D1), solve (I+h K h)x=h B, then dP=dPs-h x.
            ! The minus sign belongs to reconstruction, not this operator.
            mo=h(:,:,s)*z(:,:,s)
            call transform_from_mo(ref%coeff(:,:,s),mo,dpt(:,:,s),work)
         end do
         call profile_stop(scope_kernel)
         call profile_start(profile,scope_kernel,'response.kernel')
         call apply_gxtb_kernel(env,state,ref%density,dpt,kdp)
         call profile_stop(scope_kernel)
         call env%check(failed); if(failed) return
         call profile_start(profile,scope_kernel,'response.mo_transforms')
         do s=1,ns
            call transform_to_mo(ref%coeff(:,:,s),kdp(:,:,s),mo,work)
            ap(:,:,s)=z(:,:,s)+h(:,:,s)*mo
            if(kt>0.0_wp) call project_diagonal(ap(:,:,s),h(:,:,s))
         end do
         call profile_stop(scope_kernel)
         denom=sum(z*ap)
         if(.not.ieee_is_finite(denom)) exit
         if(denom<=tiny(1.0_wp)) exit
         alpha=rz/denom; x=x+alpha*z; r=r-alpha*ap
         rr=sqrt(sum(r*r)); result%iterations=it; result%residual=rr/max(bnorm,tiny(1.0_wp))
         if(.not.ieee_is_finite(rr)) exit
         if(result%residual<=eps_tol) then
            result%converged=.true.; exit
         end if
         ! CG residual is projected in the finite-temperature number-conserving subspace.
         do s=1,ns
            if(kt>0.0_wp) call project_diagonal(r(:,:,s),h(:,:,s))
         end do
         rznew=sum(r*r); if(rz<=tiny(1.0_wp)) exit
         beta=rznew/rz; z=r+beta*z; rz=rznew
      end do
      call profile_stop(scope)
   end if
   call profile_count(profile,'cg_iterations',result%iterations)
   call profile_metric(profile,'response.final_residual',result%residual)
   if(.not.result%converged) then
      call env%error('Matrix-free response CG failed to converge; relative residual='//real_text(result%residual), &
         & 'solve_gxtb_response'); return
   end if
   call profile_start(profile,scope,'response.mo_transforms')
   dpt=dps
   do s=1,ns
      mo=-h(:,:,s)*x(:,:,s)
      call transform_from_mo(ref%coeff(:,:,s),mo,dpt(:,:,s),work)
      dpt(:,:,s)=dpt(:,:,s)+dps(:,:,s)
   end do
   call profile_stop(scope)
   call profile_start(profile,scope,'response.kernel')
   call apply_gxtb_kernel(env,state,ref%density,dpt,kdp)
   call profile_stop(scope)
   call env%check(failed)
   if(failed) then
      result%converged=.false.
      return
   end if
   call profile_start(profile,scope,'response.mo_transforms')
   dft=fy+kdp; dwt=0.0_wp
   do s=1,ns
      call transform_to_mo(ref%coeff(:,:,s),dft(:,:,s),mo,work)
      if(kt>0.0_wp) then
         mu_num=0.0_wp; mu_den=0.0_wp
         do p=1,n
            mu_num=mu_num+d1m(p,p,s)*(mo(p,p)-ref%eps(p,s)*mof(p,p,s))
            mu_den=mu_den+d1m(p,p,s)
         end do
      end if
      mo=d2m(:,:,s)*mo-d3m(:,:,s)*mof(:,:,s)
      if(mu_den<0.0_wp) then
         do p=1,n
            mo(p,p)=mo(p,p)-ref%eps(p,s)*d1m(p,p,s)*(mu_num/mu_den)
         end do
      end if
      call transform_from_mo(ref%coeff(:,:,s),mo,dwt(:,:,s),work)
   end do
   call profile_stop(scope)
   if(.not.all(ieee_is_finite(dpt)).or..not.all(ieee_is_finite(dwt)).or..not.all(ieee_is_finite(dft))) then
      result%converged=.false.; call env%error('Nonfinite response output','solve_gxtb_response'); return
   end if
   allocate(result%dp(n,n,ns),result%dw(n,n,ns),result%df(n,n,ns))
   result%dp=0.5_wp*(dpt+transpose3(dpt)); result%dw=0.5_wp*(dwt+transpose3(dwt)); result%df=0.5_wp*(dft+transpose3(dft))
   call profile_stop(scope_total)
end subroutine

!> Transform an AO matrix C^T A C using BLAS-backed O(n^3) products.
subroutine transform_to_mo(c,a,mo,work)
   real(wp), intent(in) :: c(:,:),a(:,:)
   real(wp), intent(out) :: mo(:,:),work(:,:)
   call mctc_gemm(c,a,work,transa='T')
   call mctc_gemm(work,c,mo)
end subroutine

!> Transform an MO matrix C A C^T using BLAS-backed O(n^3) products.
subroutine transform_from_mo(c,mo,a,work)
   real(wp), intent(in) :: c(:,:),mo(:,:)
   real(wp), intent(out) :: a(:,:),work(:,:)
   call mctc_gemm(c,mo,work)
   call mctc_gemm(work,c,a,transb='T')
end subroutine

!> Project diagonal occupation response along the finite-temperature chemical-potential mode.
subroutine project_diagonal(a,h)
   real(wp), intent(inout) :: a(:,:)
   real(wp), intent(in) :: h(:,:)
   integer :: p
   real(wp) :: vv,den
   den=0.0_wp; vv=0.0_wp
   do p=1,size(a,1)
      den=den+h(p,p)**2; vv=vv+h(p,p)*a(p,p)
   end do
   if(den>0.0_wp) then
      do p=1,size(a,1)
         a(p,p)=a(p,p)-h(p,p)*(vv/den)
      end do
   end if
end subroutine

pure function transpose3(a) result(b)
   real(wp), intent(in) :: a(:,:,:)
   real(wp) :: b(size(a,2),size(a,1),size(a,3))
   integer :: s
   do s=1,size(a,3); b(:,:,s)=transpose(a(:,:,s)); end do
end function

function real_text(x) result(text)
   real(wp), intent(in) :: x
   character(48) :: text
   write(text,'(es14.6)') x
end function
end module xtb_gxtb_response
