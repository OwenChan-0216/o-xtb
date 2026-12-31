! SPDX-License-Identifier: LGPL-3.0-or-later
!> g-xTB SCF input and result records (program conventions adapted from axtb 296b286).
module xtb_gxtb_scf_types
   use xtb_mctc_accuracy, only : wp
   implicit none
   private
   public :: scf_options,scf_result
   !> Molecular SCF parameters. Negative one selects parity for the spin.
   type :: scf_options
      integer :: uhf=-1, max_iter=250, history=7
      real(wp) :: accuracy=1.0_wp, temperature=0.0_wp, damping=0.2_wp
      !> Maximum Fermi number error before spin scaling (electrons).
      !> Allow a tighter oracle without changing the program default.
      real(wp) :: occupation_tol=sqrt(epsilon(1.0_wp))
   end type

   !> Trace valid through iterations. Occupations include both spins for
   !> restricted jobs. Density, orbitals and mixed Fock are from the same
   !> diagonalization. entropy_term is -T*S (Eh), already included in energy.
   type :: scf_result
      type(scf_options) :: settings
      !> Identity of the converged reference only (bohr, e, K).
      integer :: resolved_uhf=-1
      integer, allocatable :: atoms(:)
      real(wp), allocatable :: coordinates(:,:)
      real(wp) :: charge=0.0_wp,temperature=0.0_wp,occupation_tol=sqrt(epsilon(1.0_wp))
      logical :: converged=.false.
      integer :: iterations=0, fallbacks=0
      real(wp) :: energy=0.0_wp, core=0.0_wp, terms(14)=0.0_wp, entropy_term=0.0_wp
      real(wp), allocatable :: energies(:),residual(:),electrons(:,:),occupations(:,:,:)
      !> Input density of the last raw Fock build (for program-mode gradients).
      real(wp), allocatable :: input_density(:,:,:)
      real(wp), allocatable :: density(:,:,:),coeff(:,:,:),eps(:,:),mixed(:,:,:),overlap(:,:)
   end type

end module xtb_gxtb_scf_types
