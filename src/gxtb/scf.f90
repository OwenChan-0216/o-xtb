! SPDX-License-Identifier: LGPL-3.0-or-later
!> Cold g-xTB 2.0.1 SCF (Froitzheim et al., doi:10.26434/chemrxiv-2025-bjxvt).
!> Program conventions adapted from axtb 296b286 scf.rs, strategy.rs,
!> occupations.rs and base/src/occupations.rs. All energies in hartree.
module xtb_gxtb_scf
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_blas, only : mctc_gemm
   use xtb_mctc_lapack, only : lapack_sygv,lapack_getrf,lapack_getrs
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_fixed, only : fixed_geometry,prepare_fixed,initial_fock,evaluate_fixed
   implicit none
   private
   public :: scf_options,scf_result,run_gxtb_scf,diis_weights
   real(wp), parameter :: kb=3.166808578545117e-6_wp ! program Eh/K

   !> Molecular SCF parameters. Negative one selects parity for the spin.
   type :: scf_options
      integer :: uhf=-1, max_iter=250, history=7
      real(wp) :: accuracy=1.0_wp, temperature=0.0_wp, damping=0.2_wp
   end type

   !> Trace valid through iterations. Occupations include both spins for
   !> restricted jobs. Density, orbitals and mixed Fock are from the same
   !> diagonalization. entropy_term is -T*S (Eh), already included in energy.
   type :: scf_result
      logical :: converged=.false.
      integer :: iterations=0, fallbacks=0
      real(wp) :: energy=0.0_wp, core=0.0_wp, terms(14)=0.0_wp, entropy_term=0.0_wp
      real(wp), allocatable :: energies(:),residual(:),electrons(:,:),occupations(:,:,:)
      !> Input density of the last raw Fock build (for program-mode gradients).
      real(wp), allocatable :: input_density(:,:,:)
      real(wp), allocatable :: density(:,:,:),coeff(:,:,:),eps(:,:),mixed(:,:,:),overlap(:,:)
   end type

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
subroutine fill(env,nel,kt,eps,occ,ts)
   type(TEnvironment), intent(inout) :: env
   real(wp), intent(in) :: nel,kt,eps(:)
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
      if (abs(diff)<=sqrt(epsilon(diff))) exit
      if (der<=sqrt(tiny(der))) exit
      mu=mu+diff/der
   end do
   if (abs(diff)>sqrt(epsilon(diff))) then
      call env%error('g-xTB thermal occupation failed','run_gxtb_scf')
      return
   end if
   do i=1,n
      x=occ(i)
      if (x>0.0_wp.and.x<1.0_wp) ts=ts+kt*(x*log(x)+(1-x)*log(1-x))
   end do
end subroutine

subroutine diagonalize(env,s,f,nel,kt,factor,eps,c,occ,density,ts)
   type(TEnvironment), intent(inout) :: env
   real(wp), intent(in) :: s(:,:),f(:,:),nel,kt,factor
   real(wp), intent(out) :: eps(:),c(:,:),occ(:),density(:,:),ts
   real(wp), allocatable :: tmp(:,:),work(:)
   integer :: n,info,i
   logical :: failed
   n=size(eps)
   allocate(tmp(n,n),work(64*n))
   tmp=s
   c=f
   call lapack_sygv(1,'V','L',n,c,n,tmp,n,eps,work,size(work),info)
   if (info/=0.or..not.all(ieee_is_finite(eps))) then
      call env%error('g-xTB generalized eigensolve failed; check overlap','run_gxtb_scf')
      return
   end if
   call fill(env,nel,kt,eps,occ,ts)
   call env%check(failed)
   if (failed) return
   occ=occ*factor
   ts=ts*factor
   do i=1,n
      tmp(:,i)=c(:,i)*occ(i)
   end do
   call mctc_gemm(tmp,c,density,transb='T')
   density=0.5_wp*(density+transpose(density))
end subroutine

!> Cold-start g-xTB 2.0.1 SCF. xyz is in bohr, charge in e and temperature
!> in K. Nonconvergence sets env error and retains the diagnostic trace.
subroutine run_gxtb_scf(env,z,xyz,charge,opts,res)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge
   type(scf_options), intent(in) :: opts
   type(scf_result), intent(out) :: res
   type(fixed_geometry) :: state
   type(mixer) :: hist
   real(wp), allocatable :: f0(:,:),raw(:,:,:),f(:,:,:),p(:,:),m(:,:),spin(:,:)
   real(wp) :: neutral,nel,target(2),kt,ts,prev,de,factor
   integer :: n,ns,s,it,limit,uhf
   logical :: failed,emet,rmet
   if (.not.all(ieee_is_finite([opts%accuracy,opts%temperature,opts%damping,charge]))) then
      call env%error('Nonfinite SCF settings','run_gxtb_scf')
      return
   end if
   limit=opts%max_iter
   if (limit<1.or.opts%history<1.or.opts%accuracy<=0.0_wp.or.opts%temperature<0.0_wp.or.opts%uhf< -1 &
      & .or.opts%damping<=0.0_wp.or.opts%damping>1.0_wp) then
      call env%error('Invalid g-xTB SCF options','run_gxtb_scf')
      return
   end if
   call prepare_fixed(env,z,xyz,charge,state,n,res%core)
   call env%check(failed)
   if (failed) return
   call initial_fock(env,state,res%overlap,neutral,f0)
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
   raw=spread(f0,3,ns)
   prev=0.0_wp
   kt=opts%temperature*kb
   emet=.false.
   rmet=.false.
   do it=1,limit
      call mix(hist,it,opts,raw,res%mixed,res%residual(it),res%fallbacks)
      if (it>1) res%input_density=res%density
      res%entropy_term=0.0_wp
      do s=1,ns
         call diagonalize(env,res%overlap,res%mixed(:,:,s),target(s),kt,factor,res%eps(:,s),res%coeff(:,:,s), &
            & res%occupations(:,s,it),res%density(:,:,s),ts)
         call env%check(failed)
         if (failed) return
         res%entropy_term=res%entropy_term+ts
         res%electrons(s,it)=sum(res%density(:,:,s)*res%overlap)
      end do
      p=sum(res%density,dim=3)
      m=0.0_wp
      if (ns==2) m=res%density(:,:,1)-res%density(:,:,2)
      call evaluate_fixed(env,state,p,m,res%terms,f)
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
      if (res%converged) return
      hist%enabled=hist%enabled.or.it>=3.or.abs(de)<1.e-12_wp
      raw(:,:,1)=sum(f(:,:,:6),dim=3)+sum(f(:,:,8:14),dim=3)
      if (ns==2) then
         spin=f(:,:,7)+f(:,:,15)+f(:,:,16)
         raw(:,:,2)=raw(:,:,1)-spin
         raw(:,:,1)=raw(:,:,1)+spin
      end if
   end do
   call env%error('g-xTB SCF iteration limit reached','run_gxtb_scf')
end subroutine
end module xtb_gxtb_scf
