! SPDX-License-Identifier: LGPL-3.0-or-later
!> Molecular g-xTB 2.0.1 adapter. Froitzheim et al., doi:10.26434/chemrxiv-2025-bjxvt.
module xtb_gxtb_calculator
   use xtb_mctc_accuracy, only : wp
   use xtb_type_calculator, only : TCalculator
   use xtb_type_environment, only : TEnvironment
   use xtb_type_molecule, only : TMolecule
   use xtb_type_restart, only : TRestart
   use xtb_type_data, only : scc_results
   use xtb_fixparam, only : fixset
   use xtb_gxtb_scf, only : scf_options,scf_result
   use xtb_gxtb_gradient, only : run_gxtb_gradient
   implicit none
   private
   public :: TGxTBCalculator,newGxTBCalculator

   !> Cold-only calculator. No wavefunction or geometry cache across calls.
   type, extends(TCalculator) :: TGxTBCalculator
      type(scf_options) :: options
      integer :: iterations=0, spin=0
   contains
      procedure :: singlepoint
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
   call run_gxtb_gradient(env,mol%at,mol%xyz,mol%chrg,self%options,state,grad)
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
end module xtb_gxtb_calculator
