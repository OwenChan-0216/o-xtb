! This file is part of xtb.
!
! Copyright (C) 2026 xtb contributors
!
! xtb is free software: you can redistribute it and/or modify it under
! the terms of the GNU Lesser General Public License as published by
! the Free Software Foundation, either version 3 of the License, or
! (at your option) any later version.
!
! xtb is distributed in the hope that it will be useful,
! but WITHOUT ANY WARRANTY; without even the implied warranty of
! MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
! GNU Lesser General Public License for more details.
!
! You should have received a copy of the GNU Lesser General Public License
! along with xtb.  If not, see <https://www.gnu.org/licenses/>.

!> Common Hessian request metadata shared by native and landscape workflows.
module xtb_hessian_request
   use xtb_mctc_accuracy, only : wp
   implicit none(type, external)
   private

   public :: hessian_request, new_hessian_request, hessian_source_id
   integer, parameter, public :: hess_numerical = 1, hess_model = 2, hess_file = 3
   integer, parameter, public :: hess_analytic = 4, hess_response = 5
   character(9), parameter :: sources(*) = [character(9) :: 'numerical', 'model', 'file', 'analytic', 'response']

   !> Explicit provenance and numerical policy for a Hessian build.
   type :: hessian_request
      !> Source: numerical, model, file, analytic or response.
      character(len=:), allocatable :: source
      integer :: source_id = 0 ! zero for a caller-provided custom provider
      !> Central-difference step in bohr.
      real(wp) :: step = 0.005_wp
      !> SCF accuracy for displaced points or the stationary reference.
      real(wp) :: scf_accuracy = 0.3_wp
      !> Atom-level mask of skipped FD displacements ($fix freeze: in native runs).
      logical, allocatable :: frozen(:)
      !> Fixed atoms ($fix atoms:), distinct from omitted displacements.
      logical, allocatable :: fixed(:)
      !> Consumer projection policy.  This records policy; consumers retain
      !> their established projection implementation.
      character(len=:), allocatable :: projection
      !> Restart policy used across the displacement sequence.
      character(len=:), allocatable :: restart
      !> File name for source=file.
      character(len=:), allocatable :: filename
   end type hessian_request

contains

!> Built-in source names after the caller's case normalization.
pure integer function hessian_source_id(source) result(id)
   character(*), intent(in) :: source
   integer :: i
   id = 0
   do i = 1, size(sources)
      if (source == sources(i)) then
         id = i
         return
      end if
   end do
end function hessian_source_id

!> Bind the selected source to the geometry and effective numerical policies.
subroutine new_hessian_request(request, source, step, scf_accuracy, projection, restart, nat, frozen, fixed, filename)
   !> Request to populate
   type(hessian_request), intent(out) :: request
   !> Hessian source name
   character(len=*), intent(in) :: source
   !> Central-difference step in bohr
   real(wp), intent(in) :: step
   !> SCF accuracy
   real(wp), intent(in) :: scf_accuracy
   !> Projection policy
   character(len=*), intent(in) :: projection
   !> Restart policy
   character(len=*), intent(in) :: restart
   !> Number of atoms. Both masks always have this extent.
   integer, intent(in) :: nat
   logical, intent(in), optional :: frozen(nat), fixed(nat)
   !> Optional Hessian file name
   character(len=*), intent(in), optional :: filename

   request%source = trim(source)
   request%source_id = hessian_source_id(source)
   request%step = step
   request%scf_accuracy = scf_accuracy
   allocate(request%frozen(nat), request%fixed(nat), source=.false.)
   if (present(frozen)) request%frozen = frozen
   if (present(fixed)) request%fixed = fixed
   request%projection = trim(projection)
   request%restart = trim(restart)
   if (present(filename)) request%filename = trim(filename)
end subroutine new_hessian_request

end module xtb_hessian_request
