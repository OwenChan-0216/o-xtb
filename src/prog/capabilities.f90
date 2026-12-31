! SPDX-License-Identifier: LGPL-3.0-or-later
!> Main CLI capability contract. Unknown facts defer to the actual calculator.
module xtb_prog_capabilities
   implicit none
   private
   public :: capability_rejection, write_capability_guide
   integer, parameter, public :: cap_gxtb=1, cap_gfn0=2, cap_gfn1=3, cap_gfn2=4, cap_gfnff=5, cap_other=6
   character(*), parameter, public :: gx_native_error = '--gxtb requires a landscape optimizer'
   character(*), parameter, public :: gx_restart_error = &
      '--gxtb supports only cold SCF here; pin is limited to serial numerical --lvib with --lvib-sccacc <= 1e-7'
   character(*), parameter :: native_pbc_error = &
      'Native periodic GFN1-xTB and GFN2-xTB calculations are deprecated and unsupported.'
   character(*), parameter :: band_error = &
      'the band searches (--lts-method neb|cineb|autoneb|string|gsm) do not support $fix'
   character(*), parameter :: irc_error = 'the reaction path (--lirc) does not support $fix'
   character(14), parameter :: names(6) = [character(14) :: &
      'g-xTB','GFN0-xTB','GFN1-xTB','GFN2-xTB','GFN-FF','optional/other']
   integer, parameter :: energy=1, gradient=2, stress=3, pbc=4
   character(14), parameter :: fields(8) = [character(14) :: &
      'Energy','Gradient','Stress','PBC','Solvent','Dipole','Polarizability','Restart']
   integer, parameter :: no=0, yes=1, unk=-1
   character(7), parameter :: label(-1:1) = [character(7) :: 'unknown','no','yes']
   ! A yes denotes an available route, not convergence for every system.
   ! Restart here is electronic state reuse, not topology or trajectory I/O.
   integer, parameter :: facts(8,6) = reshape([ &
      yes,yes,no, no, no, no, no, no,  & ! g-xTB
      yes,yes,unk,yes,unk,unk,unk,unk, & ! GFN0
      yes,yes,unk,no, yes,yes,unk,yes, & ! GFN1
      yes,yes,unk,no, yes,yes,unk,yes, & ! GFN2
      yes,yes,yes,yes,unk,unk,unk,unk, & ! GFN-FF
      unk,unk,unk,unk,unk,unk,unk,unk], [8,6])
   integer, parameter :: sp=1, grad=2, fd=3, cell=4
   character(14), parameter :: tasks(4) = [character(14) :: 'SP','gradient','num-Hessian','periodic cell']
   integer, parameter :: needs(4,4) = reshape([ &
      energy,0,0,0, energy,gradient,0,0, energy,gradient,0,0, energy,gradient,stress,pbc], [4,4])
contains
   !> Return the first known missing requirement; unknown is not a rejection.
   function capability_rejection(backend, flag, periodic, suite, band, fixed, cell_opt) result(message)
      integer, intent(in) :: backend
      character(*), intent(in) :: flag
      logical, intent(in) :: periodic, suite, band, fixed, cell_opt
      character(:), allocatable :: message
      integer :: task, i, feature
      message = ''
      if (periodic) then
         if (backend == cap_gxtb .and. facts(pbc,backend)==no) then
            message = '--gxtb requires a 3D nonperiodic molecule'
         else if (suite) then
            message = trim(flag)//' runs the landscape suite, which does not support periodic boundary conditions: '// &
               'use --opt --method pbc_lbfgs for native GFN-FF periodic optimisation'
         else if (facts(pbc,backend)==no) then
            message = native_pbc_error//' Use --tblite if available.'
         end if
         if (len(message)>0) return
      end if
      if (suite .and. fixed) then
         if (band) message = band_error//'; remove $fix or use a single-ended search.'
         if (flag=='--lirc') message = irc_error//'; remove $fix for a mass-weighted path.'
         if (len(message)>0) return
      end if
      select case (flag)
      case ('--sp'); task = sp
      case ('--hess'); task = fd
      case (''); return ! Preserve native tasks whose detailed requirements are not declared.
      case default; task = grad
      end select
      if (periodic .and. cell_opt) task = cell
      do i=1,size(needs,1)
         feature = needs(i,task)
         if (feature==0) exit
         if (facts(feature,backend)==no) then
            message = trim(flag)//' requires '//trim(fields(feature))//' from '//trim(names(backend))
            return
         end if
      end do
   end function capability_rejection

   !> Show the same facts and conditional limitations used by CLI preflight.
   subroutine write_capability_guide(iunit,topic)
      integer, intent(in) :: iunit
      character(*), intent(in) :: topic
      integer :: b,t,i,f
      character(:), allocatable :: line
      if (topic=='methods') then
         write(iunit,'(a)') 'Methods and task compatibility', &
            '--method selects a task engine; --gxtb is separate from --gfn.', &
            'Calculator capabilities (unknown is not a refusal; Restart = electronic):'
         write(iunit,'(a)') 'Calculator     Energy  Grad    Stress  PBC     Solvent Dipole  Polar   Restart'
         do b=1,size(names)
            write(iunit,'(a14,8(1x,a7))') names(b), label(facts(:,b))
         end do
         do t=1,size(tasks)
            line = trim(tasks(t))//': '
            do i=1,size(needs,1)
               f = needs(i,t)
               if (f==0) exit
               if (i>1) line = line//' + '
               if (f==pbc) then
                  line = line//'PBC'
               else
                  line = line//achar(iachar(fields(f)(1:1))+32)//trim(fields(f)(2:))
               end if
            end do
            if (t==fd) line = line//' (numerical Hessian)'
            write(iunit,'(a)') line
         end do
         write(iunit,'(a)') 'Polar = polarizability; Restart = electronic state reuse.', &
            gx_native_error, gx_restart_error, band_error, irc_error, &
            '  oxtb molecule.xyz --gxtb --lopt', '  oxtb --help --lts neb'
      else
         write(iunit,'(a)') 'Periodic optimisation', 'Calculator     PBC     Stress'
         do b=1,size(names)
            write(iunit,'(a14,2(1x,a7))') names(b),label(facts(pbc,b)),label(facts(stress,b))
         end do
      end if
      write(iunit,'(a)') 'Periodic cell optimisation needs stress and PBC. Landscape tasks reject PBC.', &
         native_pbc_error, 'This native restriction does not apply to --tblite or other calculators.', &
         'g-xTB requires an isolated 3D molecule. On quartz, GFN-FF converged;', &
         'GFN0 entered the native route but did not converge within 720 steps.', &
         '  oxtb quartz.coord --gfn ff --opt --method pbc_lbfgs'
   end subroutine write_capability_guide
end module xtb_prog_capabilities
