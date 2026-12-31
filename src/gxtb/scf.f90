! SPDX-License-Identifier: LGPL-3.0-or-later
!> Cold g-xTB 2.0.1 SCF (Froitzheim et al., doi:10.26434/chemrxiv-2025-bjxvt).
!> Program conventions adapted from axtb 296b286 scf.rs, strategy.rs,
!> occupations.rs and base/src/occupations.rs. All energies in hartree.
module xtb_gxtb_scf
   use xtb_gxtb_scf_types, only : scf_options,scf_result
   use xtb_gxtb_restart, only : gxtb_snapshot
   use xtb_gxtb_projection, only : project_gxtb_density
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_blas, only : mctc_gemm
   use xtb_mctc_lapack, only : lapack_sygv,lapack_getrf,lapack_getrs
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_fixed, only : fixed_geometry,gradient_workspace,prepare_fixed,release_fixed,initial_fock,evaluate_fixed, &
      & matches_fixed_geometry,neutral_electrons
   use xtb_gxtb_profile, only : profile_context,profile_scope,profile_start,profile_stop,profile_count,profile_metric, &
      & profile_iteration,profile_set,profile_bytes
   use, intrinsic :: iso_fortran_env, only : int64
   implicit none
   private
   public :: scf_options,scf_result,run_gxtb_scf,diis_weights,validate_response_reference
   real(wp), parameter :: kb=3.166808578545117e-6_wp ! program Eh/K

   !> Full (both triangles, all spin channels together) Fock DIIS history.
   type :: mixer
      logical :: enabled=.false.
      integer :: count=0
      real(wp), allocatable :: f(:,:,:,:),r(:,:,:,:),gram(:,:)
   end type
contains

!> Constrained Pulay coefficients. A singular Gram system selects the
!> latest unmixed input, never a change of model, spin or temperature.
subroutine diis_weights(gram,weights,ok)
   real(wp), intent(in) :: gram(:,:)
   real(wp), intent(out) :: weights(:)
   logical, intent(out) :: ok
   real(wp), allocatable :: a(:,:),rhs(:,:)
   integer, allocatable :: piv(:)
   integer :: n,k,info
   k=size(weights)
   n=k+1
   ok=.false.
   weights=0.0_wp
   if (k==0.or.any(shape(gram)/=[k,k])) return
   weights(k)=1.0_wp
   if (.not.all(ieee_is_finite(gram))) return
   allocate(a(n,n),rhs(n,1),piv(n))
   a=1.0_wp
   a(:k,:k)=gram
   a(n,n)=0.0_wp
   rhs=0.0_wp
   rhs(n,1)=1.0_wp
   call lapack_getrf(n,n,a,n,piv,info)
   if (info/=0) return
   call lapack_getrs('N',n,1,a,n,piv,rhs,n,info)
   if (info/=0.or..not.all(ieee_is_finite(rhs))) return
   weights=rhs(:k,1)
   ok=.true.
end subroutine

subroutine mix(hist,it,opts,raw,mixed,residual,fallbacks)
   type(mixer), intent(inout) :: hist
   integer, intent(in) :: it
   type(scf_options), intent(in) :: opts
   real(wp), intent(in) :: raw(:,:,:)
   real(wp), intent(inout) :: mixed(:,:,:)
   real(wp), intent(out) :: residual
   integer, intent(inout) :: fallbacks
   integer :: i,k,n,ns,depth
   real(wp), allocatable :: delta(:,:,:),w(:)
   logical :: ok
   if (it==1) then
      mixed=raw
      residual=0.0_wp
      return
   end if
   delta=raw-mixed
   residual=norm2(delta)/sqrt(real(size(delta),wp))
   if (.not.hist%enabled) mixed=mixed+opts%damping*delta
   if (it<3) then
      if (hist%enabled) mixed=raw
      return
   end if
   depth=min(opts%history,opts%max_iter)
   if (.not.allocated(hist%f)) then
      n=size(raw,1)
      ns=size(raw,3)
      allocate(hist%f(n,n,ns,depth),hist%r(n,n,ns,depth),hist%gram(depth,depth))
   end if
   if (hist%count==depth) then
      do i=1,depth-1
         hist%f(:,:,:,i)=hist%f(:,:,:,i+1)
         hist%r(:,:,:,i)=hist%r(:,:,:,i+1)
      end do
      hist%gram(:depth-1,:depth-1)=hist%gram(2:,2:)
   end if
   k=min(hist%count+1,depth)
   hist%count=k
   hist%f(:,:,:,k)=raw
   hist%r(:,:,:,k)=delta
   do i=1,k
      hist%gram(i,k)=sum(delta*hist%r(:,:,:,i))
      hist%gram(k,i)=hist%gram(i,k)
   end do
   if (.not.hist%enabled) return
   allocate(w(k))
   call diis_weights(hist%gram(:k,:k),w,ok)
   if (.not.ok) fallbacks=fallbacks+1
   mixed=0.0_wp
   do i=1,k
      mixed=mixed+w(i)*hist%f(:,:,:,i)
   end do
end subroutine

! The reference has fractional zero-K electron counts. At finite temperature
! its Newton target is instead the occupied-level index, ties rounded down.
subroutine fill(env,nel,kt,eps,occ,ts,occupation_tol)
   type(TEnvironment), intent(inout) :: env
   real(wp), intent(in) :: nel,kt,eps(:),occupation_tol
   real(wp), intent(out) :: occ(:),ts
   integer :: h,n,i,it
   real(wp) :: rem,mu,x,total,der,diff
   n=size(eps)
   ! A fully polarized atom can have a slightly negative minority target
   ! from fractional reference populations. Match the reference Aufbau
   ! rule: no filled orbitals and the signed remainder in orbital one.
   h=max(0,floor(nel))
   rem=nel-h
   occ=0.0_wp
   occ(:h)=1.0_wp
   if (h<n) occ(h+1)=rem
   ts=0.0_wp
   if (rem>0.5_wp) h=h+1
   if (kt<=0.0_wp.or.h==0) return
   mu=0.5_wp*(eps(h)+eps(min(h+1,n)))
   do it=1,200
      total=0.0_wp
      der=0.0_wp
      do i=1,n
         x=(eps(i)-mu)/kt
         if (x>=50.0_wp) then
            occ(i)=0.0_wp
         else
            x=exp(x)
            occ(i)=1.0_wp/(1+x)
            der=der+x*occ(i)**2/kt
         end if
         total=total+occ(i)
      end do
      diff=h-total
      if (abs(diff)<=occupation_tol) exit
      if (der<=sqrt(tiny(der))) exit
      mu=mu+diff/der
   end do
   if (abs(diff)>occupation_tol) then
      call env%error('g-xTB thermal occupation failed','run_gxtb_scf')
      return
   end if
   do i=1,n
      x=occ(i)
      if (x>0.0_wp.and.x<1.0_wp) ts=ts+kt*(x*log(x)+(1-x)*log(1-x))
   end do
end subroutine

subroutine diagonalize(env,s,f,nel,kt,factor,eps,c,occ,density,ts,occupation_tol,profile)
   type(TEnvironment), intent(inout) :: env
   real(wp), intent(in) :: s(:,:),f(:,:),nel,kt,factor,occupation_tol
   real(wp), intent(out) :: eps(:),c(:,:),occ(:),density(:,:),ts
   type(profile_context), optional, target, intent(inout) :: profile
   type(profile_scope) :: scope
   real(wp), allocatable :: tmp(:,:),work(:)
   integer :: n,info,i
   logical :: failed
   n=size(eps)
   allocate(tmp(n,n),work(64*n))
   tmp=s
   c=f
   call profile_start(profile,scope,'scf.eigensolve')
   call lapack_sygv(1,'V','L',n,c,n,tmp,n,eps,work,size(work),info)
   call profile_stop(scope)
   if (info/=0.or..not.all(ieee_is_finite(eps))) then
      call env%error('g-xTB generalized eigensolve failed; check overlap','run_gxtb_scf')
      return
   end if
   call profile_start(profile,scope,'scf.occupancy')
   call fill(env,nel,kt,eps,occ,ts,occupation_tol)
   call profile_stop(scope)
   call env%check(failed)
   if (failed) return
   occ=occ*factor
   ts=ts*factor
   call profile_start(profile,scope,'scf.density')
   do i=1,n
      tmp(:,i)=c(:,i)*occ(i)
   end do
   call mctc_gemm(tmp,c,density,transb='T')
   density=0.5_wp*(density+transpose(density))
   call profile_stop(scope)
end subroutine

!> Cold by default; an explicit seed supplies only the first density, never DIIS. xyz is in bohr, charge in e and temperature
!> in K. Nonconvergence sets env error and retains the diagnostic trace.
subroutine run_gxtb_scf(env,z,xyz,charge,opts,res,profile,workspace,seed)
   use xtb_gxtb_fixed, only : fixed_parts,evaluate_parts,assemble_parts
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge
   type(scf_options), intent(in) :: opts
   type(scf_result), intent(out) :: res
   type(profile_context), optional, target, intent(inout) :: profile
   type(gradient_workspace), optional, target, intent(out) :: workspace
   type(gxtb_snapshot), optional, intent(in) :: seed
   type(profile_scope) :: scope,part
   type(fixed_geometry) :: state
   type(mixer) :: hist
   type(fixed_parts) :: parts
   real(wp), allocatable :: f0(:,:),raw(:,:,:),p(:,:),m(:,:)
   real(wp) :: neutral,nel,target(2),kt,ts,prev,de,factor
   integer :: n,ns,s,it,limit,uhf
   logical :: failed,emet,rmet
   if (.not.all(ieee_is_finite([opts%accuracy,opts%temperature,opts%damping,charge,opts%occupation_tol]))) then
      call env%error('Nonfinite SCF settings','run_gxtb_scf')
      return
   end if
   limit=opts%max_iter
   if (limit<1.or.opts%history<1.or.opts%accuracy<=0.0_wp.or.opts%temperature<0.0_wp.or.opts%uhf< -1 &
      & .or.opts%damping<=0.0_wp.or.opts%damping>1.0_wp.or.opts%occupation_tol<=0.0_wp &
      & .or.opts%occupation_tol>sqrt(epsilon(1.0_wp))) then
      call env%error('Invalid g-xTB SCF options','run_gxtb_scf')
      return
   end if
   if (present(seed)) then
      if (.not.seed%compatible(z,charge,opts)) then
         call env%error('Incompatible g-xTB electronic seed','run_gxtb_scf')
         return
      end if
   end if
   call profile_start(profile,scope,'scf.initialization')
   if (present(workspace)) then
      call prepare_fixed(env,z,xyz,charge,state,n,res%core,profile,workspace%g)
   else
      call prepare_fixed(env,z,xyz,charge,state,n,res%core,profile)
   end if
   call env%check(failed)
   if (failed) return
   call profile_start(profile,part,'scf.initial_fock')
   if (present(seed)) then
      call initial_fock(env,state,res%overlap,neutral,profile=profile)
   else
      call initial_fock(env,state,res%overlap,neutral,f0,profile)
   end if
   call profile_stop(part)
   call profile_stop(scope)
   call env%check(failed)
   if (failed) return
   nel=neutral-charge
   if (nel<0.0_wp.or.nel>2.0_wp*n) then
      call env%error('Invalid electron count for g-xTB basis','run_gxtb_scf')
      return
   end if
   uhf=opts%uhf
   if (uhf==-1) uhf=mod(nint(nel),2)
   target=[nel+uhf,nel-uhf]/2
   if (mod(nint(nel)-uhf,2)/=0.or.target(1)>n.or.uhf>nint(nel)) then
      call env%error('Incompatible g-xTB spin and electron count','run_gxtb_scf')
      return
   end if
   ns=merge(2,1,uhf>0)
   factor=real(3-ns,wp)
   allocate(res%energies(limit),res%residual(limit),res%electrons(ns,limit),res%occupations(n,ns,limit))
   allocate(res%density(n,n,ns),res%coeff(n,n,ns),res%eps(n,ns),res%mixed(n,n,ns),raw(n,n,ns),m(n,n))
   if (present(profile)) then
      call profile_set(profile,'nao',n)
      call profile_set(profile,'electrons',nint(nel))
      call profile_set(profile,'spin_channels',ns)
      call profile_bytes(profile,'density_bytes',size(res%density,kind=int64))
      call profile_bytes(profile,'coeff_bytes',size(res%coeff,kind=int64))
      call profile_bytes(profile,'fock_bytes',size(raw,kind=int64))
   end if
   if (present(seed)) then
      block
         type(scf_result) :: ref
         real(wp), allocatable :: guess(:,:,:)
         real(wp) :: terms(14)
         call seed%read(env,ref)
         if (ref%resolved_uhf/=uhf) then
            call env%error('Incompatible g-xTB seed spin','run_gxtb_scf')
            return
         end if
         call env%check(failed)
         if (failed) return
         if (seed%matches(z,xyz,charge,opts)) then
            guess=ref%density
         else
            call project_gxtb_density(env,z,xyz,charge,ref,res%overlap,guess)
            call env%check(failed)
            if (failed) return
         end if
         p=sum(guess,dim=3)
         m=0.0_wp
         if (ns==2) m=guess(:,:,1)-guess(:,:,2)
         call evaluate_parts(env,state,p,m,terms,parts,profile)
         call env%check(failed)
         if (failed) return
         call assemble_parts(state,parts,raw)
         call profile_count(profile,'scf.seeded',1)
      end block
   else
      raw=spread(f0,3,ns)
   end if
   prev=0.0_wp
   kt=opts%temperature*kb
   emet=.false.
   rmet=.false.
   do it=1,limit
      call profile_start(profile,scope,'scf.iteration')
      call profile_count(profile,'scf.iterations',1)
      call profile_start(profile,part,'scf.diis')
      call mix(hist,it,opts,raw,res%mixed,res%residual(it),res%fallbacks)
      call profile_stop(part)
      if (it>1) res%input_density=res%density
      res%entropy_term=0.0_wp
      do s=1,ns
         call profile_start(profile,part,'scf.diagonalize')
         call diagonalize(env,res%overlap,res%mixed(:,:,s),target(s),kt,factor,res%eps(:,s),res%coeff(:,:,s), &
            & res%occupations(:,s,it),res%density(:,:,s),ts,opts%occupation_tol,profile)
         call profile_stop(part)
         call env%check(failed)
         if (failed) return
         res%entropy_term=res%entropy_term+ts
         res%electrons(s,it)=sum(res%density(:,:,s)*res%overlap)
      end do
      p=sum(res%density,dim=3)
      m=0.0_wp
      if (ns==2) m=res%density(:,:,1)-res%density(:,:,2)
      call profile_start(profile,part,'scf.fixed_evaluation')
      call evaluate_parts(env,state,p,m,res%terms,parts,profile)
      call profile_stop(part)
      call env%check(failed)
      if (failed) return
      res%iterations=it
      res%energy=res%core+sum(res%terms)+res%entropy_term
      res%energies(it)=res%energy
      de=res%energy-prev
      prev=res%energy
      ! The program latches the two convergence tests independently and
      ! returns this mixed-Fock density, without a final unmixed solve.
      emet=emet.or.abs(de)<1.e-6_wp*opts%accuracy
      rmet=rmet.or.(it>1.and.res%residual(it)<2.e-5_wp*opts%accuracy)
      res%converged=emet.and.rmet
      if (present(profile)) call profile_iteration(profile,it,res%energy,res%residual(it),res%converged)
      if (it>1) call profile_metric(profile,'scf.energy_delta',abs(de))
      call profile_metric(profile,'scf.density_residual',res%residual(it))
      call profile_metric(profile,'scf.iteration_count',real(it,wp))
      call profile_metric(profile,'scf.converged',real(merge(1,0,res%converged),wp))
      if (res%converged) then
         res%settings=opts
         res%atoms=z; res%coordinates=xyz; res%resolved_uhf=uhf
         res%charge=charge; res%temperature=opts%temperature
         res%occupation_tol=opts%occupation_tol
         if (present(workspace)) call release_fixed(state,workspace)
         call profile_stop(scope)
         return
      end if
      hist%enabled=hist%enabled.or.it>=3.or.abs(de)<1.e-12_wp
      call profile_start(profile,part,'scf.assemble_fock')
      call assemble_parts(state,parts,raw)
      call profile_stop(part)
      call profile_stop(scope)
   end do
   call env%error('g-xTB SCF iteration limit reached','run_gxtb_scf')
end subroutine

!> Check the cold full-spectrum reference before differentiating it.
!> The SCF's two latched tests are not a bound on the final Fock mismatch.
!> Reject stale snapshots and require a stationary reference (Eh); never
!> tighten the requested accuracy, change temperature (K) or re-solve here.
subroutine validate_response_reference(env,state,ref,temperature)
   type(TEnvironment), intent(inout) :: env
   type(fixed_geometry), intent(in) :: state
   type(scf_result), intent(in) :: ref
   real(wp), intent(in) :: temperature
   real(wp), parameter :: ftol=1.e-8_wp
   real(wp), allocatable :: p(:,:),m(:,:),parts(:,:,:),f(:,:),work(:,:),checkmat(:,:),spin(:,:)
   real(wp) :: energy(14),nel,target(2),ts,factor
   real(wp), allocatable :: expected(:)
   integer :: n,ns,s,it,i,uhf
   logical :: failed
   if (.not.allocated(ref%electrons)) goto 900
   if (.not.ref%converged.or..not.allocated(ref%atoms).or..not.allocated(ref%coordinates) &
      & .or..not.allocated(ref%overlap).or..not.allocated(ref%density).or..not.allocated(ref%coeff) &
      & .or..not.allocated(ref%eps).or..not.allocated(ref%occupations).or..not.allocated(ref%mixed)) goto 900
   n=size(ref%overlap,1); ns=size(ref%density,3); it=ref%iterations
   if (n<1.or.ns<1.or.ns>2.or.it<1.or.it>size(ref%occupations,3)) goto 900
   if (size(ref%electrons,1)/=ns.or.size(ref%electrons,2)<it) goto 900
   if (.not.all(ieee_is_finite(ref%electrons(:,it)))) goto 900
   if (any(shape(ref%coeff)/=[n,n,ns]).or.any(shape(ref%density)/=[n,n,ns]) &
      & .or.any(shape(ref%mixed)/=[n,n,ns]).or.any(shape(ref%eps)/=[n,ns]) &
      & .or.size(ref%occupations,1)/=n.or.size(ref%occupations,2)/=ns) goto 900
   if (.not.all(ieee_is_finite([temperature,ref%temperature,ref%charge,ref%occupation_tol])).or. &
      & .not.all(ieee_is_finite(ref%coordinates)).or..not.all(ieee_is_finite(ref%overlap)).or. &
      & .not.all(ieee_is_finite(ref%density)).or..not.all(ieee_is_finite(ref%coeff)).or. &
      & .not.all(ieee_is_finite(ref%mixed)).or..not.all(ieee_is_finite(ref%eps)).or. &
      & .not.all(ieee_is_finite(ref%occupations(:,:,it)))) goto 900
   if (temperature<0.0_wp.or.temperature/=ref%temperature) goto 900
   if (ref%occupation_tol<=0.0_wp.or.ref%occupation_tol>sqrt(epsilon(1.0_wp))) goto 900
   if (.not.matches_fixed_geometry(state,ref%atoms,ref%coordinates,ref%charge,ref%overlap)) goto 900
   ! Reuse the SCF occupation convention, including the neutral-table
   ! fractional populations. A temperature label alone is not evidence
   ! that the saved orbitals have the corresponding Fermi occupations.
   nel=neutral_electrons(state)-ref%charge
   uhf=ref%resolved_uhf
   if (uhf<0.or.uhf>nint(nel).or.ns/=merge(2,1,uhf>0)) goto 900
   target=[nel+uhf,nel-uhf]/2
   if (mod(nint(nel)-uhf,2)/=0.or.target(1)>n) goto 900
   factor=real(3-ns,wp)
   allocate(expected(n))
   do s=1,ns
      if (abs(ref%electrons(s,it)-factor*target(s))>factor*sqrt(epsilon(1.0_wp))+1.e-10_wp) goto 900
      call fill(env,target(s),temperature*kb,ref%eps(:,s),expected,ts,ref%occupation_tol)
      call env%check(failed)
      if (failed) return
      if (maxval(abs(factor*expected-ref%occupations(:,s,it)))>1.e-12_wp) goto 900
   end do
   p=sum(ref%density,dim=3)
   allocate(m(n,n),work(n,n),checkmat(n,n))
   m=0.0_wp
   if (ns==2) m=ref%density(:,:,1)-ref%density(:,:,2)
   call evaluate_fixed(env,state,p,m,energy,parts)
   call env%check(failed)
   if (failed) return
   f=sum(parts(:,:,:6),dim=3)+sum(parts(:,:,8:14),dim=3)
   if (ns==2) spin=parts(:,:,7)+parts(:,:,15)+parts(:,:,16)
   do s=1,ns
      associate(c=>ref%coeff(:,:,s),occ=>ref%occupations(:,s,it),eps=>ref%eps(:,s))
         if (any(eps(2:)<eps(:n-1)).or.any(occ<0.0_wp).or.any(occ>real(3-ns,wp))) goto 900
         call mctc_gemm(ref%overlap,c,work)
         call mctc_gemm(c,work,checkmat,transa='T')
         do i=1,n
            checkmat(i,i)=checkmat(i,i)-1.0_wp
            work(:,i)=work(:,i)*eps(i)
         end do
         if (maxval(abs(checkmat))>1.e-8_wp) goto 900
         call mctc_gemm(ref%mixed(:,:,s),c,checkmat)
         if (maxval(abs(checkmat-work))>ftol) goto 900
         do i=1,n
            work(:,i)=c(:,i)*occ(i)
         end do
         call mctc_gemm(work,c,checkmat,transb='T')
         if (maxval(abs(checkmat-ref%density(:,:,s)))>1.e-9_wp) goto 900
         work=f
         if (ns==2) work=f+real(3-2*s,wp)*spin
         if (maxval(abs(work-ref%mixed(:,:,s)))>ftol) then
            call env%error('g-xTB response requires a stationary SCF reference; tighten SCF accuracy', &
               & 'validate_response_reference')
            return
         end if
      end associate
   end do
   return
900 call env%error('Invalid, incomplete or mismatched g-xTB response reference','validate_response_reference')
end subroutine
end module xtb_gxtb_scf
