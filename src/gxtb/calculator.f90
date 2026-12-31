! SPDX-License-Identifier: LGPL-3.0-or-later
!> Molecular g-xTB 2.0.1 adapter. Froitzheim et al., doi:10.26434/chemrxiv-2025-bjxvt.
module xtb_gxtb_calculator
   use, intrinsic :: ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_type_calculator, only : TCalculator
   use xtb_type_environment, only : TEnvironment
   use xtb_type_molecule, only : TMolecule
   use xtb_type_restart, only : TRestart
   use xtb_type_data, only : scc_results
   use xtb_fixparam, only : fixset
   use xtb_gxtb_scf, only : scf_options,scf_result,run_gxtb_scf
   use xtb_gxtb_analytic_hessian, only : analytic_hessian_result,run_gxtb_analytic_hessian
   use xtb_gxtb_response_hessian, only : response_hessian_result,run_gxtb_response_hessian
   use xtb_gxtb_gradient, only : run_gxtb_gradient
   use xtb_gxtb_restart, only : gxtb_snapshot
   use xtb_gxtb_profile, only : profile_context,profile_scope,profile_start,profile_stop,profile_count
   implicit none
   private
   public :: TGxTBCalculator,newGxTBCalculator, accepts_host_restart,gxtb_curvature

   !> Cold unless a task explicitly supplies a read-only electronic seed.
   type, extends(TCalculator) :: TGxTBCalculator
      type(scf_options) :: options
      type(gxtb_snapshot), allocatable :: seed
      !> Borrowed by the serial benchmark only. The caller owns its lifetime.
      type(profile_context), pointer :: profile => null()
      integer :: iterations=0, spin=0
      !> Native Hessian selection. Landscape requests carry their own source.
      character(9) :: hessian_source='numerical'
      real(wp) :: reference_accuracy=1.e-7_wp
   contains
      procedure :: singlepoint
      procedure :: pin_center
      procedure :: hessian => cold_hessian
      procedure :: writeInfo
   end type
contains

!> Construct the independent molecular calculator. Temperature in K.
subroutine newGxTBCalculator(calc,accuracy,temperature,maxiter)
   class(TCalculator), allocatable, intent(out) :: calc
   real(wp), intent(in) :: accuracy,temperature
   integer, intent(in) :: maxiter
   allocate(TGxTBCalculator :: calc)
   calc%accuracy=accuracy
   calc%threadsafe=.false.
   select type(calc)
   type is(TGxTBCalculator)
      calc%options%temperature=temperature
      calc%options%max_iter=maxiter
   end select
end subroutine

!> Report numerical settings; spin is supplied by the molecule (-1: auto).
subroutine writeInfo(self,unit,mol)
   class(TGxTBCalculator), intent(in) :: self
   integer, intent(in) :: unit
   type(TMolecule), intent(in) :: mol
   write(unit,'(a)') '   g-xTB 2.0.1 (native Fortran, cold SCF)'
   write(unit,'(a,g0,a,g0,a,i0)') '   accuracy: ',self%accuracy,'  electronic temperature (K): ', &
      & self%options%temperature,'  maximum iterations: ',self%options%max_iter
end subroutine

!> Pin a converged central SCF at the displacement accuracy (dimensionless).
!! The host restart is never used. Only call on a task-local calculator.
subroutine pin_center(self,env,mol,accuracy)
   class(TGxTBCalculator), intent(inout) :: self
   type(TEnvironment), intent(inout) :: env
   type(TMolecule), intent(in) :: mol
   real(wp), intent(in) :: accuracy
   type(scf_result) :: ref
   type(scf_options) :: opts
   logical :: failed
   opts=self%options
   opts%uhf=mol%uhf
   opts%accuracy=accuracy
   call run_gxtb_scf(env,mol%at,mol%xyz,mol%chrg,opts,ref,profile=self%profile)
   call env%check(failed)
   if (failed) return
   if (.not.allocated(self%seed)) allocate(self%seed)
   call self%seed%commit(env,mol%at,mol%xyz,mol%chrg,opts,ref)
end subroutine

!> Energy in Eh, Cartesian derivative in Eh/bohr. The host restart object
!> is never read or populated. Strain and gap are not reported properties.
subroutine singlepoint(self,env,mol,chk,printlevel,restart,energy,gradient,sigma,hlgap,results)
   class(TGxTBCalculator), intent(inout) :: self
   type(TEnvironment), intent(inout) :: env
   type(TMolecule), intent(inout) :: mol
   type(TRestart), intent(inout) :: chk
   integer, intent(in) :: printlevel
   logical, intent(in) :: restart
   real(wp), intent(out) :: energy,gradient(:,:),sigma(:,:),hlgap
   type(scc_results), intent(out) :: results
   type(scf_result) :: state
   real(wp), allocatable :: grad(:,:)
   logical :: failed
   integer :: i,a
   results%converged=.false.
   energy=0.0_wp; gradient=0.0_wp; sigma=0.0_wp; hlgap=0.0_wp
   self%iterations=0
   self%spin=-1
   if (restart.or.self%lSolv.or.allocated(self%solvation).or.mol%npbc/=0) then
      call env%error('g-xTB requires a cold, nonperiodic gas-phase calculation','gxtb_singlepoint')
      return
   end if
   if (any(shape(gradient)/=[3,mol%n])) then
      call env%error('Invalid g-xTB gradient dimensions','gxtb_singlepoint')
      return
   end if
   self%options%accuracy=self%accuracy
   self%options%uhf=mol%uhf
   if (associated(self%profile)) call profile_count(self%profile,'gradient_calls',1)
   call run_gxtb_gradient(env,mol%at,mol%xyz,mol%chrg,self%options,state,grad,profile=self%profile,seed=self%seed)
   self%iterations=state%iterations
   call env%check(failed)
   if (failed) return
   do i=1,fixset%n
      a=fixset%atoms(i)
      if (a<1.or.a>mol%n) then
         call env%error('Invalid fixed atom index','gxtb_singlepoint')
         return
      end if
      grad(:,a)=0.0_wp
   end do
   self%spin=mol%uhf
   if (self%spin==-1) self%spin=size(state%density,3)-1
   energy=state%energy
   gradient=grad
   results%e_total=energy
   results%gnorm=norm2(gradient)
   results%converged=.true.
   if (printlevel>0) then
      write(env%unit,'(a,i0,a,i0)') '   SCF iterations: ',self%iterations,'  unpaired electrons: ',self%spin
      write(env%unit,'(a,f25.12,a)') '          | TOTAL ENERGY ',energy,' Eh   |'
      write(env%unit,'(a,f25.12,a)') '          | GRADIENT NORM',results%gnorm,' Eh/a0|'
   end if
end subroutine

!> A host request to reuse its checkpoint is meaningless for the cold solver.
logical function accepts_host_restart(calc)
   class(TCalculator), intent(in) :: calc
   select type(calc)
   class is(TGxTBCalculator)
      accepts_host_restart=.false.
   class default
      accepts_host_restart=.true.
   end select
end function

!> Common native and PES boundary: one cold reference at the requested
!> accuracy and temperature. Return symmetric unprojected curvature in
!> Eh/bohr**2 and optional dipole derivatives in e, never a fallback.
subroutine gxtb_curvature(env,calc,mol,source,step,accuracy,hess,dipgrad)
   type(TEnvironment), intent(inout) :: env
   class(TCalculator), intent(in) :: calc
   type(TMolecule), intent(in) :: mol
   character(*), intent(in) :: source
   real(wp), intent(in) :: step,accuracy
   real(wp), intent(out) :: hess(:,:)
   real(wp), optional, intent(out) :: dipgrad(:,:)
   type(scf_options) :: opts
   type(scf_result) :: ref
   type(analytic_hessian_result) :: analytic
   type(response_hessian_result) :: response
   real(wp) :: asymmetry
   type(profile_context), pointer :: profile
   type(profile_scope) :: region
   integer :: n
   logical :: failed
   n=3*mol%n
   select type(calc)
   type is(TGxTBCalculator)
      opts=calc%options
      profile=>calc%profile
   class default
      call env%error('Hessian source '//trim(source)//' requires --gxtb','gxtb_curvature'); return
   end select
   if (source/='analytic'.and.source/='response') then
      call env%error('Unknown g-xTB curvature source','gxtb_curvature'); return
   end if
   if (calc%lSolv.or.allocated(calc%solvation).or.mol%npbc/=0.or.fixset%n/=0.or.any(shape(hess)/=[n,n])) then
      call env%error('Expected an unconstrained molecular g-xTB Hessian','gxtb_curvature'); return
   end if
   if (present(dipgrad)) then
      if (any(shape(dipgrad)/=[3,n])) then
         call env%error('Invalid dipole derivative dimensions','gxtb_curvature'); return
      end if
   end if
   opts%accuracy=accuracy; opts%uhf=mol%uhf
   call profile_start(profile,region,'hessian.reference')
   call run_gxtb_scf(env,mol%at,mol%xyz,mol%chrg,opts,ref,profile=profile)
   call profile_stop(region)
   call env%check(failed); if (failed) return
   if (source=='analytic') then
      call run_gxtb_analytic_hessian(env,ref,analytic,profile=profile)
      call env%check(failed); if (failed) return
      call profile_start(profile,region,'hessian.symmetrize')
      asymmetry=analytic%asymmetry
      hess=0.5_wp*(analytic%hessian+transpose(analytic%hessian))
      if (present(dipgrad)) dipgrad=analytic%dipole_derivatives
   else
      call run_gxtb_response_hessian(env,ref,step,response,profile=profile)
      call env%check(failed); if (failed) return
      call profile_start(profile,region,'hessian.symmetrize')
      asymmetry=response%asymmetry
      hess=0.5_wp*(response%hessian+transpose(response%hessian))
      if (present(dipgrad)) dipgrad=response%dipole_derivatives
   end if
   call profile_stop(region)
   write(env%unit,'(1x,a,a,a,es12.4,a,es12.4,a)') 'g-xTB Hessian: ',trim(source), &
      & '; reference accuracy ',accuracy,'; raw asymmetry ',asymmetry,' Eh/bohr^2'
end subroutine

!> Native Hessian (Eh/bohr**2). The default TCalculator driver
!> requires restarts and cannot stop on failed displaced SCFs. Keep this
!> path independent of the landscape provider and never mutate mol0 or chk0.
subroutine cold_hessian(self,env,mol0,chk0,list,step,hess,dipgrad,polgrad,odlr,final_err)
   class(TGxTBCalculator), intent(inout) :: self
   type(TEnvironment), intent(inout) :: env
   type(TMolecule), intent(in) :: mol0
   type(TRestart), intent(in) :: chk0
   integer, intent(in) :: list(:)
   real(wp), intent(in) :: step
   real(wp), intent(inout) :: hess(:,:),dipgrad(:,:)
   real(wp), intent(inout), optional :: polgrad(:,:)
   logical, intent(in), optional :: odlr
   real(wp), intent(out), optional :: final_err
   type(TMolecule) :: mol
   type(TRestart) :: chk
   class(TGxTBCalculator), allocatable :: probe
   type(scc_results) :: result
   real(wp) :: g(3,mol0%n,2),energy,sigma(3,3),gap
   integer :: i,a,k,j,n
   logical :: failed,unsupported
   if (present(final_err)) final_err=0.0_wp
   unsupported=present(polgrad).or..not.ieee_is_finite(step)
   if (present(odlr)) unsupported=unsupported.or.odlr
   n=3*mol0%n
   if (unsupported.or.any(shape(hess)/=[n,n]).or.any(shape(dipgrad)/=[3,n]).or. &
      & any(list<1).or.any(list>mol0%n)) then
      call env%error('Unsupported g-xTB Hessian request','cold_hessian')
      return
   end if
   if (step<=0.0_wp) then
      call env%error('Invalid g-xTB Hessian step','cold_hessian')
      return
   end if
   if (self%hessian_source/='numerical') then
      if (size(list)/=mol0%n) then
         call env%error('Frozen atoms require a numerical g-xTB Hessian','cold_hessian'); return
      end if
      call gxtb_curvature(env,self,mol0,self%hessian_source,step,self%accuracy,hess,dipgrad)
      return
   end if
   call mol%copy(mol0)
   ! Preserve the reference geometry's SCF iteration count and spin for JSON.
   allocate(probe,source=self)
   dipgrad=0.0_wp ! no intensity model
   do i=1,size(list)
      a=list(i)
      do k=1,3
         do j=1,2
            mol%xyz(k,a)=mol0%xyz(k,a)+(3-2*j)*step
            call profile_count(self%profile,'cold_displacements',1)
            call probe%singlepoint(env,mol,chk,0,.false.,energy,g(:,:,j),sigma,gap,result)
            call env%check(failed)
            if (failed) return
         end do
         mol%xyz(k,a)=mol0%xyz(k,a)
         hess(:,3*(a-1)+k)=reshape((g(:,:,1)-g(:,:,2))/(2*step),[n])
      end do
   end do
end subroutine
end module xtb_gxtb_calculator
