! SPDX-License-Identifier: LGPL-3.0-or-later
!> Explicit, owned cache of an accepted converged g-xTB SCF reference.
module xtb_gxtb_restart
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_scf_types, only : scf_options, scf_result
   implicit none
   private
   public :: gxtb_snapshot

   !> Deep-owned accepted reference; no process-global SCF state is retained.
   type :: gxtb_snapshot
      private
      logical :: valid=.false.
      integer, allocatable :: z(:)
      real(wp), allocatable :: xyz(:,:)
      real(wp) :: charge=0.0_wp
      type(scf_options) :: opts
      type(scf_result) :: result
   contains
      procedure :: commit => snapshot_commit
      procedure :: matches => snapshot_matches
      procedure :: compatible => snapshot_compatible
      procedure :: read => snapshot_read
      procedure :: clear => snapshot_clear
   end type gxtb_snapshot

contains

!> Atomically replace the reference only after full identity and SCF validation.
subroutine snapshot_commit(self,env,z,xyz,charge,opts,res)
   class(gxtb_snapshot), intent(inout) :: self
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge
   type(scf_options), intent(in) :: opts
   type(scf_result), intent(in) :: res
   if (.not.valid_reference(z,xyz,charge,opts,res)) then
      call env%error('Invalid or unconverged g-xTB snapshot','gxtb_snapshot%commit')
      return
   end if
   ! Allocatable components are copied independently by intrinsic assignment.
   self%z=z
   self%xyz=xyz
   self%charge=charge
   self%opts=opts
   self%result=res
   self%valid=.true.
end subroutine snapshot_commit

!> Test complete identity, including exact coordinates and every SCF option.
logical function snapshot_matches(self,z,xyz,charge,opts)
   class(gxtb_snapshot), intent(in) :: self
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge
   type(scf_options), intent(in) :: opts
   snapshot_matches=.false.
   if (.not.self%valid) return
   if (.not.allocated(self%z).or..not.allocated(self%xyz)) return
   if (.not.valid_identity(z,xyz,charge,opts)) return
   if (size(z)/=size(self%z).or.any(shape(xyz)/=shape(self%xyz))) return
   snapshot_matches=all(z==self%z).and.all(xyz==self%xyz).and.charge==self%charge.and.same_options(opts,self%opts)
end function snapshot_matches

!> Test atom, charge and SCF-setting compatibility without requiring coordinates.
logical function snapshot_compatible(self,z,charge,opts)
   class(gxtb_snapshot), intent(in) :: self
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: charge
   type(scf_options), intent(in) :: opts
   snapshot_compatible=.false.
   if (.not.self%valid) return
   if (.not.allocated(self%z)) return
   if (.not.ieee_is_finite(charge).or..not.valid_options(opts)) return
   if (size(z)/=size(self%z)) return
   snapshot_compatible=all(z==self%z).and.charge==self%charge.and.same_options(opts,self%opts)
end function snapshot_compatible

!> Return an independent deep copy; an empty snapshot yields a default result.
subroutine snapshot_read(self,env,res)
   class(gxtb_snapshot), intent(in) :: self
   type(TEnvironment), intent(inout) :: env
   type(scf_result), intent(out) :: res
   if (.not.self%valid) then
      call env%error('No accepted g-xTB snapshot to read','gxtb_snapshot%read')
      return
   end if
   res=self%result
end subroutine snapshot_read

!> Release all owned arrays and reset the cache to its empty state.
subroutine snapshot_clear(self)
   class(gxtb_snapshot), intent(inout) :: self
   if (allocated(self%z)) deallocate(self%z)
   if (allocated(self%xyz)) deallocate(self%xyz)
   self%charge=0.0_wp
   self%opts=scf_options()
   self%result=scf_result()
   self%valid=.false.
end subroutine snapshot_clear

logical function valid_identity(z,xyz,charge,opts)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge
   type(scf_options), intent(in) :: opts
   valid_identity=.false.
   if (size(z)==0.or.any(z<=0)) return
   if (any(shape(xyz)/=[3,size(z)])) return
   if (.not.ieee_is_finite(charge).or..not.all(ieee_is_finite(xyz))) return
   if (.not.valid_options(opts)) return
   valid_identity=.true.
end function valid_identity

logical function valid_options(opts)
   type(scf_options), intent(in) :: opts
   valid_options=opts%uhf>=-1.and.opts%max_iter>0.and.opts%history>0
   if (.not.valid_options) return
   valid_options=ieee_is_finite(opts%accuracy).and.ieee_is_finite(opts%temperature).and. &
      & ieee_is_finite(opts%damping).and.ieee_is_finite(opts%occupation_tol)
   if (.not.valid_options) return
   valid_options=opts%accuracy>0.0_wp.and.opts%temperature>=0.0_wp.and. &
      & opts%damping>0.0_wp.and.opts%damping<=1.0_wp.and.opts%occupation_tol>0.0_wp.and. &
      & opts%occupation_tol<=sqrt(epsilon(1.0_wp))
end function valid_options

logical function same_options(a,b)
   type(scf_options), intent(in) :: a,b
   same_options=a%uhf==b%uhf.and.a%max_iter==b%max_iter.and.a%history==b%history.and. &
      & a%accuracy==b%accuracy.and.a%temperature==b%temperature.and.a%damping==b%damping.and. &
      & a%occupation_tol==b%occupation_tol
end function same_options

logical function valid_reference(z,xyz,charge,opts,res)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge
   type(scf_options), intent(in) :: opts
   type(scf_result), intent(in) :: res
   integer :: n,nbasis,ns,it,i
   real(wp) :: capacity
   valid_reference=.false.
   if (.not.valid_identity(z,xyz,charge,opts)) return
   if (.not.res%converged) return
   if (.not.allocated(res%atoms).or..not.allocated(res%coordinates)) return
   if (.not.allocated(res%energies).or..not.allocated(res%residual).or. &
      & .not.allocated(res%electrons).or..not.allocated(res%occupations)) return
   if (.not.allocated(res%density).or..not.allocated(res%coeff).or..not.allocated(res%eps).or. &
      & .not.allocated(res%mixed).or..not.allocated(res%overlap)) return
   n=size(z)
   nbasis=size(res%overlap,1)
   ns=merge(2,1,res%resolved_uhf>0)
   it=res%iterations
   if (it<1.or.it>size(res%energies).or.it>size(res%residual)) return
   if (size(res%atoms)/=n.or.any(shape(res%coordinates)/=[3,n])) return
   if (.not.all(ieee_is_finite(res%coordinates))) return
   if (.not.all(ieee_is_finite([res%charge,res%temperature,res%occupation_tol]))) return
   if (.not.valid_options(res%settings)) return
   if (any(res%atoms/=z).or.any(res%coordinates/=xyz)) return
   if (res%charge/=charge.or.res%temperature/=opts%temperature.or.res%occupation_tol/=opts%occupation_tol) return
   if (.not.same_options(res%settings,opts)) return
   if (opts%uhf/=-1.and.opts%uhf/=res%resolved_uhf) return
   if (nbasis<1) return
   if (size(res%electrons,1)/=ns.or.size(res%electrons,2)<it) return
   if (any(shape(res%occupations)/=[nbasis,ns,size(res%occupations,3)]).or.size(res%occupations,3)<it) return
   if (any(shape(res%density)/=[nbasis,nbasis,ns]).or.any(shape(res%coeff)/=[nbasis,nbasis,ns])) return
   if (any(shape(res%eps)/=[nbasis,ns]).or.any(shape(res%mixed)/=[nbasis,nbasis,ns]).or. &
      & any(shape(res%overlap)/=[nbasis,nbasis])) return
   if (.not.all(ieee_is_finite(res%energies(:it)))) return
   if (.not.all(ieee_is_finite(res%residual(:it))).or..not.all(ieee_is_finite(res%electrons(:,it)))) return
   if (.not.all(ieee_is_finite(res%occupations(:,:,it)))) return
   if (.not.all(ieee_is_finite(res%density)).or..not.all(ieee_is_finite(res%coeff))) return
   if (allocated(res%input_density)) then
      if (.not.all(ieee_is_finite(res%input_density))) return
   end if
   if (.not.all(ieee_is_finite(res%eps)).or..not.all(ieee_is_finite(res%mixed)).or. &
      & .not.all(ieee_is_finite(res%overlap))) return
   if (.not.ieee_is_finite(res%energy).or..not.ieee_is_finite(res%core).or. &
      & .not.ieee_is_finite(res%entropy_term).or..not.all(ieee_is_finite(res%terms))) return
   capacity=real(3-ns,wp)
   if (any(res%occupations(:,:,it)<0.0_wp).or.any(res%occupations(:,:,it)>capacity)) return
   if (any(res%electrons(:,it)<0.0_wp).or.any(res%electrons(:,it)>capacity*nbasis+1.e-8_wp)) return
   if (res%resolved_uhf<0.or.res%resolved_uhf>nint(sum(res%electrons(:,it)))) return
   if (opts%uhf==-1.and.res%resolved_uhf/=mod(nint(sum(res%electrons(:,it))),2)) return
   do i=1,ns
      if (abs(sum(res%density(:,:,i)*res%overlap)-res%electrons(i,it))>1.e-8_wp) return
   end do
   if (any(abs(sum(res%occupations(:,:,it),dim=1)-res%electrons(:,it))>max(opts%occupation_tol,1.e-8_wp))) return
   valid_reference=.true.
end function valid_reference

end module xtb_gxtb_restart
