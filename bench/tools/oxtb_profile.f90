!> Serial cold g-xTB benchmark. XYZ in Angstrom; numerical outputs in atomic
!> units except for frequencies (cm^-1). No changes to the installed CLI.
program oxtb_profile
   use, intrinsic :: iso_fortran_env, only : int64
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_filetypes, only : fileType
   use xtb_type_environment, only : TEnvironment,init
   use xtb_type_molecule, only : TMolecule
   use xtb_type_restart, only : TRestart
   use xtb_type_data, only : scc_results
   use xtb_io_reader, only : readMolecule
   use xtb_gxtb_calculator, only : TGxTBCalculator
   use xtb_gxtb_profile, only : profile_bytes
   use xtb_gxtb_profile, only : profile_context,profile_scope,profile_start,profile_stop,profile_count,profile_write
   use xtb_landscape_vib_modes, only : landscape_vib_analysis
   use xtb_landscape_results, only : landscape_vib_result
   use xtb_landscape_settings, only : landscape_vib_settings
   implicit none
   type(TEnvironment) :: env
   type(profile_context), target :: timers
   type(profile_context), pointer :: active => null()
   type(profile_scope) :: total
   character(32) :: mode
   integer :: unit,io
   logical :: failed,written

   call init(env)
   call get_command_argument(4,mode)
   if (mode=='on') then
      active=>timers
      open(newunit=unit,file='profile.json',status='new',action='write',iostat=io)
      if (io/=0) call env%error('Cannot create profile.json; use a fresh directory')
      call env%checkpoint('Cannot start profile')
   end if
   call profile_start(active,total,'total')
   call run()
   call profile_stop(total)
   call env%check(failed)
   if (associated(active)) then
      call profile_write(timers,unit,.not.failed,written)
      close(unit,iostat=io)
      if (.not.written.or.io/=0) call env%error('Could not write profile.json')
   end if
   call env%checkpoint('Profile calculation failed')
contains
   subroutine run()
      type(TGxTBCalculator) :: calc
      type(TMolecule) :: mol
      type(TRestart) :: chk
      type(scc_results) :: res
      type(landscape_vib_settings) :: settings
      type(landscape_vib_result) :: vib
      type(profile_scope) :: region
      real(wp), allocatable :: h(:,:),dip(:,:),grad(:,:)
      real(wp) :: energy,sigma(3,3),gap
      character(4096) :: input
      character(64) :: source,spin
      integer :: i,n,u,stat
      logical :: fail

      if (command_argument_count()/=4.or.(mode/='on'.and.mode/='off')) then
         call env%error('Expected: oxtb-profile input.xyz gradient|numerical|response|analytic UHF on|off'); return
      end if
      call get_command_argument(1,input,status=stat)
      if (stat/=0) then
         call env%error('Invalid input filename'); return
      end if
      call get_command_argument(2,source)
      call get_command_argument(3,spin)
      select case(source)
      case('gradient','numerical','response','analytic')
      case default
         call env%error('Invalid profile source'); return
      end select
      call profile_start(active,region,'io.read')
      open(newunit=u,file=input,status='old',action='read',iostat=stat)
      if (stat/=0) then
         call env%error('Cannot open XYZ file'); return
      end if
      call readMolecule(env,mol,u,fileType%xyz)
      close(u)
      call env%check(fail); if (fail) return
      call profile_stop(region)
      if (len_trim(spin)==0.or.verify(trim(spin),'0123456789')/=0) then
         call env%error('Expected nonnegative UHF'); return
      end if
      read(spin,*,iostat=stat) mol%uhf
      if (stat/=0.or.mol%chrg/=0.0_wp.or.mol%npbc/=0) then
         call env%error('Expected a neutral molecule and valid UHF'); return
      end if
      calc%profile=>active
      calc%accuracy=1.e-7_wp
      calc%options%temperature=0.0_wp
      call profile_count(active,'atoms',mol%n)
      n=3*mol%n
      if (source=='gradient') then
         allocate(grad(3,mol%n))
         call profile_bytes(active,'gradient_bytes',size(grad,kind=int64))
         call calc%singlepoint(env,mol,chk,0,.false.,energy,grad,sigma,gap,res)
         call env%check(fail); if (fail) return
      else
         call profile_count(active,'hessian_calls',1)
         calc%hessian_source=source
         allocate(h(n,n),dip(3,n))
         call profile_bytes(active,'hessian_bytes',size(h,kind=int64))
         call profile_bytes(active,'selected_dipole_bytes',size(dip,kind=int64))
         call profile_start(active,region,'hessian.'//trim(source))
         call calc%hessian(env,mol,chk,[(i,i=1,mol%n)],0.005_wp,h,dip)
         call env%check(fail); if (fail) return
         call profile_stop(region)
         call profile_start(active,region,'modes')
         call landscape_vib_analysis(env,mol,h,settings,vib,fail,profile=active)
         if (fail) then
            call env%error('Mode analysis failed'); return
         end if
         call env%check(fail); if (fail) return
         call profile_stop(region)
      end if
      call profile_start(active,region,'io.write')
      open(newunit=u,file='result.dat',status='new',action='write',iostat=stat)
      if (stat/=0) then
         call env%error('Cannot create result.dat; use a fresh directory'); return
      end if
      if (source=='gradient') then
         write(u,'(es26.17e3)',iostat=stat) energy,grad
      else
         write(u,'(es26.17e3)',iostat=stat) h,dip,vib%freq
      end if
      close(u,iostat=i)
      if (stat/=0.or.i/=0) call env%error('Could not write result.dat')
      call profile_stop(region)
   end subroutine run

end program oxtb_profile
