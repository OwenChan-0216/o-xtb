! SPDX-License-Identifier: LGPL-3.0-or-later
!> Deterministic cold g-xTB SCF oracle records for numerical validation.
program gxtb_scf_probe
   use, intrinsic :: ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_filetypes, only : fileType
   use xtb_type_molecule, only : TMolecule
   use xtb_io_reader, only : readMolecule
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_convert, only : aatoau
   use xtb_type_environment, only : TEnvironment,init
   use xtb_gxtb_scf, only : scf_options,scf_result
   use xtb_gxtb_gradient, only : run_gxtb_gradient
   implicit none
   type(TEnvironment) :: env
   type(scf_options) :: opts
   type(scf_result) :: res
   integer, allocatable :: z(:)
   real(wp), allocatable :: xyz(:,:),grad(:,:)
   real(wp) :: accuracy(2),temperature,charge,eres,odef
   integer :: uhf,iacc,icase,j,s,ncase,stat
   character(24) :: label
   character(1024) :: input
   logical :: failed

   call mctc_init('gxtb-scf-probe',11,.true.)
   call init(env)
   if (command_argument_count()>1) call env%error('Usage: gxtb_scf_probe [neutral-closed-shell.xyz]')
   call env%checkpoint('Invalid gxtb SCF probe arguments')
   ncase=6
   if (command_argument_count()==1) ncase=1
   accuracy=[1.0_wp,1.0e-7_wp]
   do icase=1,ncase
      do iacc=1,2
         if (command_argument_count()==1) then
            call get_command_argument(1,input,status=stat)
            if (stat/=0) call env%error('Missing or truncated XYZ path')
            call env%checkpoint('Invalid XYZ path')
            call read_xyz(trim(input),label,z,xyz,charge,uhf,temperature)
         else
            call fixture(icase,label,z,xyz,charge,uhf,temperature)
         end if
         opts=scf_options()
         opts%uhf=uhf
         opts%accuracy=accuracy(iacc)
         opts%temperature=temperature
         call run_gxtb_gradient(env,z,xyz,charge,opts,res,grad)
         call env%check(failed)
         if (failed) call env%checkpoint('gxtb SCF probe case failed: '//trim(label))
         if (.not.res%converged) call env%error('SCF not converged')
         if (.not.allocated(grad)) call env%error('gxtb SCF probe returned no gradient: '//trim(label))
         call env%checkpoint('gxtb SCF probe requires a complete gradient')
         eres=0.0_wp; odef=0.0_wp
         do s=1,size(res%coeff,3)
            eres=max(eres,maxval(abs(matmul(res%mixed(:,:,s),res%coeff(:,:,s))- &
               matmul(res%overlap,res%coeff(:,:,s))*spread(res%eps(:,s),1,size(res%eps,1)))))
            block
               real(wp), allocatable :: gram(:,:)
               allocate(gram(size(res%coeff,2),size(res%coeff,2)))
               gram=matmul(transpose(res%coeff(:,:,s)),matmul(res%overlap,res%coeff(:,:,s)))
               do j=1,size(gram,1)
                  gram(j,j)=gram(j,j)-1.0_wp
               end do
               odef=max(odef,maxval(abs(gram)))
            end block
         end do
         if (.not.ieee_is_finite(res%energy).or..not.all(ieee_is_finite(grad)).or. &
             .not.all(ieee_is_finite(res%occupations(:,:,res%iterations))).or. &
             .not.all(ieee_is_finite(res%density)).or..not.ieee_is_finite(eres).or. &
             .not.ieee_is_finite(odef)) call env%error('Nonfinite g-xTB probe result: '//trim(label))
         call env%checkpoint('gxtb SCF probe refuses nonfinite output')
         write(*,'(a)',advance='no') '{"case":"'//trim(label)//'","n_atoms":'
         write(*,'(i0,a,i0,a,i0,a)',advance='no') size(z),',"nao":',size(res%eps,1), &
            ',"spin_channels":',size(res%density,3),',"acc":'
         write(*,'(es26.17e3,a,i0,a,es26.17e3,a)',advance='no') accuracy(iacc),',"uhf":',res%resolved_uhf, &
            ',"charge":',charge,',"temperature_K":'
         write(*,'(es26.17e3,a)',advance='no') temperature,',"energy_Eh":'
         write(*,'(es26.17e3,a,i0,a,i0,a)',advance='no') res%energy,',"iterations":', &
            res%iterations,',"fallbacks":',res%fallbacks,',"converged":'
         write(*,'(a)',advance='no') 'true,"max_gen_residual":'
         write(*,'(es26.17e3,a)',advance='no') eres,',"max_S_orthogonality_defect":'
         write(*,'(es26.17e3,a)',advance='no') odef,',"gradient":['
         write(*,'(*(es26.17e3,:,","))',advance='no') grad
         write(*,'(a)',advance='no') '],"occupations":['
         write(*,'(*(es26.17e3,:,","))',advance='no') res%occupations(:,:,res%iterations)
         write(*,'(a)',advance='no') '],"spin_density":['
         write(*,'(*(es26.17e3,:,","))',advance='no') res%density
         write(*,'(a)') ']}'
         deallocate(grad,z,xyz)
      end do
   end do
contains
   subroutine read_xyz(path,name,atoms,coords,q,spin,temp)
      character(*), intent(in) :: path
      character(*), intent(out) :: name
      integer, allocatable, intent(out) :: atoms(:)
      real(wp), allocatable, intent(out) :: coords(:,:)
      real(wp), intent(out) :: q,temp
      integer, intent(out) :: spin
      type(TMolecule) :: mol
      integer :: u,io
      open(newunit=u,file=path,status='old',action='read',iostat=io)
      if (io/=0) call env%error('Cannot open XYZ input: '//trim(path))
      call env%checkpoint('Cannot read XYZ input')
      call readMolecule(env,mol,u,fileType%xyz)
      close(u)
      call env%checkpoint('Invalid XYZ input')
      if (mol%npbc/=0.or.mol%chrg/=0.0_wp.or.mol%uhf>0) call env%error('Expected neutral closed-shell molecule')
      atoms=mol%at
      coords=mol%xyz
      q=0.0_wp; temp=0.0_wp; spin=0
      if (mod(sum(atoms),2)/=0) call env%error('XYZ probe requires an even-electron neutral closed shell')
      call env%checkpoint('Unsupported XYZ electronic state')
      name='xyz_input'
   end subroutine

   subroutine fixture(which,name,atoms,coords,q,spin,temp)
      integer, intent(in) :: which
      character(*), intent(out) :: name
      integer, allocatable, intent(out) :: atoms(:)
      real(wp), allocatable, intent(out) :: coords(:,:)
      real(wp), intent(out) :: q,temp
      integer, intent(out) :: spin
      real(wp) :: shift(3),xw(3,3)
      integer :: n,m,a,ix,iy,iz
      xw(:,1)=[0.0_wp,0.0_wp,0.0_wp]
      xw(:,2)=[0.0_wp,0.757_wp,0.586_wp]
      xw(:,3)=[0.0_wp,-0.757_wp,0.586_wp]
      q=0.0_wp; spin=0; temp=0.0_wp
      select case(which)
      case(1,3)
         name='water'; if (which==3) then
            name='water_15000K'; temp=15000.0_wp
         end if
         atoms=[8,1,1]; coords=xw*aatoau
      case(2)
         name='triplet_oxygen'; atoms=[8,8]; allocate(coords(3,2))
         coords(:,1)=[0.0_wp,0.0_wp,0.0_wp]; coords(:,2)=[0.0_wp,0.0_wp,1.21_wp]
         coords=coords*aatoau; spin=2
      case(4)
         name='ammonium'; atoms=[7,1,1,1,1]; allocate(coords(3,5))
         coords(:,1)=[0.0_wp,0.0_wp,0.0_wp]
         coords(:,2)=[0.94_wp,0.0_wp,0.0_wp]
         coords(:,3)=[-0.313333333333_wp,0.887887_wp,0.0_wp]
         coords(:,4)=[-0.313333333333_wp,-0.443944_wp,0.768814_wp]
         coords(:,5)=[-0.313333333333_wp,-0.443944_wp,-0.768814_wp]
         coords=coords*aatoau; q=1.0_wp
      case(5,6)
         m=4; if (which==6) m=8
         name='water_cluster_12'; if (which==6) name='water_cluster_24'
         n=3*m; allocate(atoms(n),coords(3,n)); a=0
         do iz=0,2
            do iy=0,2
               do ix=0,3
                  if (a>=m) cycle
                  a=a+1; shift=[4.0_wp*ix,4.0_wp*iy,4.0_wp*iz]
                  atoms(3*a-2:3*a)=[8,1,1]
                  coords(:,3*a-2:3*a)=xw
                  coords(:,3*a-2)=coords(:,3*a-2)+shift
                  coords(:,3*a-1)=coords(:,3*a-1)+shift
                  coords(:,3*a)=coords(:,3*a)+shift
               end do
            end do
         end do
         coords=coords*aatoau
      end select
   end subroutine
end program gxtb_scf_probe
