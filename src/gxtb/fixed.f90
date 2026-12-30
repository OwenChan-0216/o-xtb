! SPDX-License-Identifier: LGPL-3.0-or-later
!> g-xTB 2.0.1 fixed-density evaluation in atomic units. Term ordering follows
!> the independent test exporter, not an SCF iteration or a total energy.
module xtb_gxtb_fixed
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_v201, only : ref_occ
   use xtb_gxtb_geometry, only : gxtb_geometry,prepare_gxtb_geometry
   use xtb_gxtb_basis, only : gxtb_basis,build_gxtb_basis
   use xtb_gxtb_matrices, only : gxtb_moments,build_gxtb_moments
   use xtb_gxtb_electrostatics, only : electrostatic_terms,electrostatic_kernel
   use xtb_gxtb_h0, only : one_electron
   use xtb_gxtb_exchange, only : exchange_terms,exchange_kernel
   use xtb_gxtb_revd4, only : dispersion_terms,dispersion_kernel
   use xtb_gxtb_profile, only : profile_context,profile_scope,profile_start,profile_stop,profile_set
   implicit none
   private
   public :: fixed_geometry,prepare_fixed,evaluate_fixed,initial_fock
   public :: fixed_kernel,apply_gxtb_kernel,matches_fixed_geometry,neutral_electrons
   !> Consistent geometry snapshot. Rebuild for a change of coordinates or charge.
   type :: fixed_geometry
      private
      real(wp) :: charge=0.0_wp
      integer, allocatable :: z(:)
      real(wp), allocatable :: xyz(:,:),scale(:,:),h(:,:,:),eeq(:)
      type(gxtb_basis) :: b
      type(gxtb_moments) :: ints
   end type
contains

!> Prepare the one-electron matrices for xyz in bohr and total charge in e.
!> Return the AO dimension and separate, density-independent core increment (Eh).
subroutine prepare_fixed(env,z,xyz,charge,state,nao,core,profile)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge
   type(fixed_geometry), intent(out) :: state
   integer, intent(out) :: nao
   real(wp), intent(out) :: core
   type(profile_context), optional, target, intent(inout) :: profile
   type(profile_scope) :: scope,part
   type(gxtb_geometry) :: g
   logical :: failed
   nao=0
   core=0.0_wp
   call profile_start(profile,scope,'fixed.initialization')
   call prepare_gxtb_geometry(env,z,xyz,charge,g,profile)
   call env%check(failed)
   if (failed) return
   call profile_start(profile,part,'fixed.basis')
   call build_gxtb_basis(env,z,g%q,g%basis_cn,state%b)
   call profile_stop(part)
   call env%check(failed)
   if (failed) return
   call profile_start(profile,part,'fixed.moments_s_d_q')
   call build_gxtb_moments(env,state%b,xyz,state%ints)
   call profile_stop(part)
   call env%check(failed)
   if (failed) return
   call profile_start(profile,part,'fixed.h0')
   call one_electron(env,z,xyz,g%cn,state%b,state%ints,state%h)
   call profile_stop(part)
   call env%check(failed)
   if (failed) return
   state%charge=charge
   state%xyz=xyz
   state%scale=g%scale
   state%eeq=g%q
   state%z=z
   nao=state%b%nao
   if (present(profile)) call profile_set(profile,'nshell',state%b%nsh)
   core=g%core
   call profile_stop(scope)
end subroutine

!> Reference valence population (electrons), including fractional table remainders.
real(wp) function neutral_electrons(state) result(neutral)
   type(fixed_geometry), intent(in) :: state
   integer :: i,a
   neutral=0.0_wp
   associate(b=>state%b)
      do i=1,b%nsh
         a=b%shell_atom(i)
         neutral=neutral+ref_occ(i-b%first_shell(a)+1,state%z(a))
      end do
   end associate
end function

!> Cold start: distribute EEQ-BC over reference occupations, with zero
!> density, moments and spin. Return overlap, neutral electron count and
!> initial Fock in Eh. This is not a physical density evaluation.
subroutine initial_fock(env,state,s,neutral,fock,profile)
   type(TEnvironment), intent(inout) :: env
   type(fixed_geometry), intent(in) :: state
   real(wp), allocatable, intent(out) :: s(:,:),fock(:,:)
   real(wp), intent(out) :: neutral
   type(profile_context), optional, target, intent(inout) :: profile
   type(profile_scope) :: scope
   real(wp), allocatable :: zero(:,:),f(:,:,:),pot(:)
   real(wp) :: e(7),ed(2)
   integer :: n,a,i,j,k
   logical :: failed
   if (.not.allocated(state%z)) then
      call env%error('Unprepared SCF geometry','initial_fock')
      return
   end if
   associate(b=>state%b)
      n=b%nao
      allocate(zero(n,n),pot(b%nat))
      zero=0.0_wp
      s=state%ints%s
      neutral=neutral_electrons(state)
      call profile_start(profile,scope,'fixed.initial_electrostatics')
      call electrostatic_terms(env,state%z,state%xyz,state%scale,b,state%ints,zero,zero,e,f,guess=state%eeq)
      call profile_stop(scope)
      call env%check(failed)
      if (failed) return
      call profile_start(profile,scope,'fixed.initial_revd4')
      call dispersion_terms(state%z,state%xyz,state%eeq,ed,pot)
      call profile_stop(scope)
      fock=sum(state%h,dim=3)+sum(f(:,:,:6),dim=3)
      do i=1,n
         a=b%shell_atom(b%ao_shell(i))
         do j=1,n
            k=b%shell_atom(b%ao_shell(j))
            fock(i,j)=fock(i,j)-0.5_wp*s(i,j)*(pot(a)+pot(k))
         end do
      end do
   end associate
end subroutine

!> Evaluate 14 terms (Eh) and their nonzero Fock blocks (Eh). P=Pa+Pb,
!> M=Pa-Pb. F(:,:,1:14) holds P derivatives except slot 7 (spin, M only).
!> Slots 15:16 are the additional M derivatives of exchange and bond order.
!> Terms: isotropic 1:4, repulsion, AES, spin, H0, anisotropy, ACP, revD4
!> two-body and ATM, exchange, bond order. Core increment is not included.
subroutine evaluate_fixed(env,state,p,m,e,f,profile)
   type(TEnvironment), intent(inout) :: env
   type(fixed_geometry), intent(in) :: state
   real(wp), intent(in) :: p(:,:),m(:,:)
   real(wp), intent(out) :: e(14)
   real(wp), allocatable, intent(out) :: f(:,:,:)
   type(profile_context), optional, target, intent(inout) :: profile
   type(profile_scope) :: scope
   real(wp), allocatable :: qs(:),qa(:),pot(:),first(:,:,:),fp(:,:,:),fm(:,:,:)
   integer :: i,j,n,a,c
   logical :: failed
   if (.not.allocated(state%z)) then
      call env%error('Unprepared fixed-density geometry','evaluate_fixed')
      return
   end if
   associate(b=>state%b,s=>state%ints%s)
      call profile_start(profile,scope,'fixed.electrostatics')
      call electrostatic_terms(env,state%z,state%xyz,state%scale,b,state%ints,p,m,e(:7),first,qs,qa)
      call profile_stop(scope)
      call env%check(failed)
      if (failed) return
      n=b%nao
      allocate(f(n,n,16),pot(b%nat))
      f(:,:,:7)=first
      deallocate(first)
      f(:,:,8:10)=state%h
      do i=8,10
         e(i)=sum(p*f(:,:,i))
      end do
      call profile_start(profile,scope,'fixed.revd4')
      call dispersion_terms(state%z,state%xyz,qa,e(11:12),pot)
      call profile_stop(scope)
      do i=1,n
         a=b%shell_atom(b%ao_shell(i))
         do j=1,n
            c=b%shell_atom(b%ao_shell(j))
            f(i,j,11)=-0.5_wp*(pot(a)+pot(c))*s(i,j)
         end do
      end do
      f(:,:,12)=0.0_wp
      call profile_start(profile,scope,'fixed.exchange')
      call exchange_terms(state%z,state%xyz,b,s,qs,p,m,e(13:14),fp,fm)
      call profile_stop(scope)
      f(:,:,13:14)=fp
      f(:,:,15:16)=fm
   end associate
   if (.not.all(ieee_is_finite(e)).or..not.all(ieee_is_finite(f))) &
      & call env%error('Nonfinite fixed-density result','evaluate_fixed')
end subroutine

!> Exact identity check for a response snapshot (xyz in bohr, charge in e).
logical function matches_fixed_geometry(state,z,xyz,charge,s) result(ok)
   type(fixed_geometry), intent(in) :: state
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge,s(:,:)
   ok=.false.
   if (.not.allocated(state%z)) return
   if (size(z)/=size(state%z).or.any(shape(xyz)/=shape(state%xyz))) return
   if (any(shape(s)/=shape(state%ints%s))) return
   ok=all(z==state%z).and.all(xyz==state%xyz).and.charge==state%charge.and.all(s==state%ints%s)
end function

!> Fixed-geometry g-xTB kernel in Eh for a symmetric total/spin density
!> variation (electrons). Same slot order as evaluate_fixed. See axtb
!> 296b286, gxtb response.rs::fock_response; no differentiation of DIIS.
subroutine fixed_kernel(env,state,p,m,dp,dm,df)
   type(TEnvironment), intent(inout) :: env
   type(fixed_geometry), intent(in) :: state
   real(wp), intent(in) :: p(:,:),m(:,:),dp(:,:),dm(:,:)
   real(wp), allocatable, intent(out) :: df(:,:,:)
   real(wp), allocatable :: qs(:),qa(:),dqs(:),dqa(:),dv(:)
   integer :: n,i,j,a,c
   logical :: failed
   if (.not.allocated(state%z)) then
      call env%error('Unprepared g-xTB kernel geometry','fixed_kernel')
      return
   end if
   n=state%b%nao
   if (.not.valid_matrix(p).or..not.valid_matrix(m).or..not.valid_matrix(dp).or..not.valid_matrix(dm)) then
      call env%error('Expected finite symmetric AO density and variation','fixed_kernel')
      return
   end if
   allocate(df(n,n,16),dv(state%b%nat))
   df=0.0_wp ! H0, anisotropy and ACP are constant; ATM has no charge derivative.
   associate(b=>state%b,s=>state%ints%s)
      call electrostatic_kernel(env,state%z,state%xyz,state%scale,b,state%ints,p,dp,dm, &
         & df(:,:,:7),qs,qa,dqs,dqa)
      call env%check(failed)
      if (failed) then
         deallocate(df)
         return
      end if
      call dispersion_kernel(state%z,state%xyz,qa,dqa,dv)
      do j=1,n
         c=b%shell_atom(b%ao_shell(j))
         do i=1,n
            a=b%shell_atom(b%ao_shell(i))
            df(i,j,11)=-0.5_wp*(dv(a)+dv(c))*s(i,j)
         end do
      end do
      call exchange_kernel(state%z,state%xyz,b,s,qs,p,m,dqs,dp,dm,df(:,:,13:14),df(:,:,15:16))
   end associate
   if (.not.all(ieee_is_finite(df))) then
      deallocate(df)
      call env%error('Nonfinite g-xTB Fock kernel','fixed_kernel')
   end if
contains
   logical function valid_matrix(x) result(ok)
      real(wp), intent(in) :: x(:,:)
      ok=.false.
      if (any(shape(x)/=[n,n])) return
      if (.not.all(ieee_is_finite(x))) return
      ok=maxval(abs(x-transpose(x)))<=1.e-10_wp*max(1.0_wp,maxval(abs(x)))
   end function
end subroutine

!> Apply the density kernel (Eh) to spin-resolved AO variations, using
!> the same restricted (total) or alpha/beta conventions as run_gxtb_scf.
subroutine apply_gxtb_kernel(env,state,density,delta,df)
   type(TEnvironment), intent(inout) :: env
   type(fixed_geometry), intent(in) :: state
   real(wp), intent(in) :: density(:,:,:),delta(:,:,:)
   real(wp), intent(out) :: df(:,:,:)
   real(wp), allocatable :: parts(:,:,:),spin(:,:),dspin(:,:)
   integer :: n,ns
   logical :: failed
   n=size(density,1); ns=size(density,3)
   if (n<1.or.size(density,2)/=n.or.ns<1.or.ns>2.or.any(shape(delta)/=shape(density)) &
      & .or.any(shape(df)/=shape(density)).or..not.all(ieee_is_finite(density)).or..not.all(ieee_is_finite(delta))) then
      call env%error('Invalid spin density or kernel dimensions','apply_gxtb_kernel')
      return
   end if
   allocate(spin(n,n),dspin(n,n))
   spin=0.0_wp; dspin=0.0_wp
   if (ns==2) then
      spin=density(:,:,1)-density(:,:,2)
      dspin=delta(:,:,1)-delta(:,:,2)
   end if
   call fixed_kernel(env,state,sum(density,dim=3),spin,sum(delta,dim=3),dspin,parts)
   call env%check(failed)
   if (failed) return
   df(:,:,1)=sum(parts(:,:,:6),dim=3)+sum(parts(:,:,8:14),dim=3)
   if (ns==2) then
      spin=parts(:,:,7)+parts(:,:,15)+parts(:,:,16)
      df(:,:,2)=df(:,:,1)-spin
      df(:,:,1)=df(:,:,1)+spin
   end if
end subroutine
end module xtb_gxtb_fixed
