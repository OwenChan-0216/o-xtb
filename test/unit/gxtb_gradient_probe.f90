! SPDX-License-Identifier: LGPL-3.0-or-later
!> Stream cold SCF energy and analytic gradients for independent numerical tests.
program gxtb_gradient_probe
   use xtb_mctc_accuracy, only : wp
   use mctc_io_convert, only : aatoau
   use xtb_type_environment, only : TEnvironment,init
   use xtb_gxtb_scf, only : scf_result,scf_options,run_gxtb_scf
   use xtb_gxtb_gradient, only : run_gxtb_gradient
   implicit none
   type(TEnvironment) :: env
   type(scf_options) :: opts
   type(scf_result) :: res
   real(wp), allocatable :: xyz(:,:),grad(:,:)
   integer, allocatable :: z(:)
   integer :: n,i,ios,mode
   real(wp) :: charge
   logical :: failed
   call init(env)
   do
      read(*,*,iostat=ios) mode,n,charge,opts%uhf,opts%accuracy,opts%temperature,opts%max_iter
      if (ios/=0) exit
      allocate(z(n),xyz(3,n))
      do i=1,n
         read(*,*) z(i),xyz(:,i)
      end do
      if (mode==2) xyz=xyz*aatoau
      if (mode==0) then
         call run_gxtb_scf(env,z,xyz,charge,opts,res)
      else
         call run_gxtb_gradient(env,z,xyz,charge,opts,res,grad)
      end if
      call env%check(failed)
      if (failed) then
         write(*,*) 'ERROR',allocated(grad),res%iterations
         exit
      end if
      write(*,'(*(es26.17e3))') res%energy
      if (mode/=0) write(*,'(*(es26.17e3))') grad
      deallocate(z,xyz)
   end do
end program
