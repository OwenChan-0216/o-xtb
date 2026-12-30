!> Cold native-GFN gradient benchmark. Input coordinates are read by xtb's
!> molecule reader; result.dat contains energy and Cartesian gradient in a.u.
program oxtb_gfn_profile
   use, intrinsic :: ieee_arithmetic, only : ieee_is_finite
   use, intrinsic :: iso_fortran_env, only : int64
   use xtb_gxtb_profile, only : profile_bytes
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_filetypes, only : fileType
   use xtb_type_environment, only : TEnvironment,init
   use xtb_type_molecule, only : TMolecule
   use xtb_type_restart, only : TRestart
   use xtb_type_solvation, only : TSolvation
   use xtb_solv_gbsa, only : TBorn
   use xtb_type_data, only : scc_results
   use xtb_io_reader, only : readMolecule
   use xtb_xtb_calculator, only : TxTBCalculator,newXTBCalculator,newWavefunction
   use xtb_gfnff_calculator, only : TGFFCalculator,newGFFCalculator
   use xtb_scf, only : scf
   use xtb_peeq, only : peeq
   use xtb_gxtb_profile, only : profile_context,profile_scope,profile_start,profile_stop,profile_count,profile_write
   implicit none

   type(TEnvironment) :: env
   type(profile_context), target :: timers
   type(profile_context), pointer :: active => null()
   type(profile_scope) :: total
   character(32) :: method,mode
   integer :: unit,io
   logical :: failed,written

   ! The legacy parameter reader uses the global MCTC I/O handler.
   call mctc_init('oxtb-gfn-profile',11,.true.)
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
      type(TMolecule) :: mol
      type(TRestart) :: chk
      type(TBorn), allocatable :: gbsa
      class(TSolvation), allocatable :: solvation
      type(scc_results) :: res
      type(TxTBCalculator) :: calc
      type(TGFFCalculator) :: ff
      type(profile_scope) :: region
      real(wp), allocatable :: gradient(:,:)
      real(wp) :: energy,egap,sigma(3,3)
      character(4096) :: input
      character(64) :: uhf_text
      integer :: stat,u,close_stat,level
      logical :: fail

      if (command_argument_count()/=4.or.(mode/='on'.and.mode/='off')) then
         call env%error('Expected: oxtb-gfn-profile INPUT METHOD UHF on|off'); return
      end if
      call get_command_argument(1,input,status=stat)
      if (stat/=0.or.len_trim(input)==0) then
         call env%error('Invalid input filename'); return
      end if
      call get_command_argument(2,method)
      select case(trim(method))
      case('gfn0'); level=0
      case('gfn1'); level=1
      case('gfn2'); level=2
      case('gfnff'); level=-1
      case default
         call env%error('METHOD must be gfn0, gfn1, gfn2, or gfnff'); return
      end select
      call get_command_argument(3,uhf_text,status=stat)
      if (stat/=0.or.len_trim(uhf_text)==0.or.verify(trim(uhf_text),'0123456789')/=0) then
         call env%error('UHF must be a nonnegative integer'); return
      end if

      call profile_start(active,region,'io.read')
      open(newunit=u,file=trim(input),status='old',action='read',iostat=stat)
      if (stat/=0) then
         call env%error('Cannot open input file'); return
      end if
      if (index(trim(input),'.coord',back=.true.)==len_trim(input)-5.and.len_trim(input)>5) then
         call readMolecule(env,mol,u,fileType%tmol)
      else
         call readMolecule(env,mol,u,fileType%xyz)
      end if
      close(u)
      call env%check(fail); if (fail) return
      call profile_stop(region)
      read(uhf_text,*,iostat=stat) mol%uhf
      if (stat/=0.or.mol%chrg/=0.0_wp) then
         call env%error('Expected a neutral molecule and valid UHF'); return
      end if
      if (level<=0.and.mol%uhf/=0) then
         call env%error('The GFN0 and GFN-FF probes require UHF 0'); return
      end if
      call mol%update
      if (mol%npbc>0.and.(level==1.or.level==2)) then
         call env%error('GFN1 and GFN2 do not support periodic input'); return
      end if
      call profile_count(active,'atoms',mol%n)
      allocate(gradient(3,mol%n))
      call profile_bytes(active,'gradient_bytes',size(gradient,kind=int64))
      energy=0.0_wp; egap=0.0_wp; sigma=0.0_wp; gradient=0.0_wp
      if (level<0) then
         call profile_start(active,region,'init.gfnff')
         call newGFFCalculator(env,mol,ff,'.param_gfnff.xtb',.false., &
            & printlevel=0,write_topology=.false.,profile=active)
         call env%check(fail); if (fail) return
         call profile_stop(region)
         call profile_start(active,region,'singlepoint')
         call profile_count(active,'gradient_calls',1)
         call ff%singlepoint(env,mol,chk,0,.false.,energy,gradient,sigma,egap,res)
         call env%check(fail); if (fail) return
         call profile_stop(region)
      else
         call profile_start(active,region,'init.'//trim(method))
         call newXTBCalculator(env,mol,calc,method=level)
         call env%check(fail); if (fail) return
         call profile_count(active,'electrons',nint(sum(mol%z)-mol%chrg))
         ! GFN uses one spatial density matrix even for unequal occupations.
         call profile_count(active,'spin_channels',1)
         call profile_count(active,'nao',calc%basis%nao)
         call profile_count(active,'nshell',calc%basis%nshell)
         if (level>0) then
            associate(nel=>nint(sum(mol%z)))
               if (mod(nel,2)/=mod(mol%uhf,2).or.mol%uhf>min(nel,2*calc%basis%nao-nel)) then
                  call env%error('UHF incompatible with electron count or basis'); return
               end if
            end associate
         end if
         call newWavefunction(env,mol,calc,chk)
         call env%check(fail); if (fail) return
         call profile_bytes(active,'density_bytes',size(chk%wfn%P,kind=int64))
         call profile_bytes(active,'coeff_bytes',size(chk%wfn%C,kind=int64))
         call profile_stop(region)
         call profile_start(active,region,'singlepoint')
         call profile_count(active,'gradient_calls',1)
         if (level==0) then
            call peeq(env,mol,chk%wfn,calc%basis,calc%xtbData,gbsa,egap,calc%etemp, &
               & 0,.true.,.true.,calc%accuracy,energy,gradient,sigma,res,profile=active)
         else
            call scf(env,mol,chk%wfn,calc%basis,calc%pcem,calc%xtbData,solvation, &
               & egap,calc%etemp,calc%maxiter,0,.false.,.true.,calc%accuracy, &
               & energy,gradient,res,profile=active)
         end if
         call env%check(fail); if (fail) return
         if (.not.res%converged) then
            call env%error('Unconverged electronic calculation'); return
         end if
         call profile_stop(region)
      end if
      if (.not.ieee_is_finite(energy).or..not.all(ieee_is_finite(gradient))) then
         call env%error('Nonfinite energy or gradient'); return
      end if
      call profile_start(active,region,'io.write')
      open(newunit=u,file='result.dat',status='new',action='write',iostat=stat)
      if (stat/=0) then
         call env%error('Cannot create result.dat; use a fresh directory'); return
      end if
      write(u,'(es26.17e3)',iostat=stat) energy,gradient
      close(u,iostat=close_stat)
      if (stat/=0.or.close_stat/=0) call env%error('Could not write result.dat')
      call profile_stop(region)
   end subroutine run

end program oxtb_gfn_profile
