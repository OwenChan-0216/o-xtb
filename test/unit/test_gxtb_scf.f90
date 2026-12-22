! SPDX-License-Identifier: LGPL-3.0-or-later
!> Program-mode g-xTB 2.0.1 cold SCF checks, atomic units unless specified.
module test_gxtb_scf
   use ieee_arithmetic, only : ieee_is_finite,ieee_value,ieee_quiet_nan
   use testdrive, only : new_unittest, unittest_type, error_type, check
   use xtb_mctc_accuracy, only : wp
   use mctc_io_convert, only : aatoau
   use xtb_type_environment, only : TEnvironment,init
   use xtb_gxtb_scf, only : scf_options,scf_result,run_gxtb_scf,diis_weights
   use xtb_gxtb_fixed, only : fixed_geometry,prepare_fixed,evaluate_fixed
   use xtb_gxtb_calculator, only : newGxTBCalculator
   use xtb_landscape_engine, only : landscape_engine,new_landscape_engine
   use xtb_landscape_settings, only : p_landscape_restart_warm
   use xtb_type_calculator, only : TCalculator
   use xtb_type_data, only : scc_results
   use xtb_type_molecule, only : TMolecule,init
   use xtb_type_restart, only : TRestart
   implicit none
   private
   public :: collect_gxtb_scf
contains
!> Register SCF convergence, replay and failure probes.
subroutine collect_gxtb_scf(testsuite)
   type(unittest_type), allocatable, intent(out) :: testsuite(:)
   testsuite=[new_unittest('official-scf',official),new_unittest('diis-singular',singular), &
      & new_unittest('invalid-scf',invalid),new_unittest('last-mixed-density',replay), &
      & new_unittest('stretched-h2-branches',branches),new_unittest('calculator-aba',calculator_aba), &
      & new_unittest('pes-electronic-state',pes_state)]
end subroutine

subroutine pes_state(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(TMolecule) :: mol
   type(TRestart) :: chk
   class(TCalculator), allocatable :: calc
   type(landscape_engine) :: engine
   real(wp) :: xyz(3,2),e(4),g(3,2),h(6,6)
   logical :: failed
   integer :: i
   call init(env)
   xyz=0.0_wp
   xyz(1,2)=1.4_wp
   call init(mol,[character(len=1) :: 'H','H'],xyz)
   call newGxTBCalculator(calc,1.0_wp,0.0_wp,250)
   call new_landscape_engine(engine)
   engine%ctrl%etemp=0.0_wp
   call engine%set_calculator(calc)
   do i=1,4
      mol%uhf=merge(2,0,i==2)
      mol%chrg=merge(2.0_wp,0.0_wp,i==4)
      call engine%energy_gradient(env,mol,chk,e(i),g,failed)
      call check(error,.not.failed,'PES electronic state failed')
      if (allocated(error)) return
   end do
   call check(error,e(1)==e(3).and.abs(e(2)-e(1))>0.01_wp.and.abs(e(4)-e(3))>0.01_wp,'stale electronic state')
   if (allocated(error)) return
   engine%ctrl%restart_mode=p_landscape_restart_warm
   call engine%energy_gradient(env,mol,chk,e(1),g,failed)
   call check(error,failed,'warm restart passed through cache')
   if (allocated(error)) return
   call env%rescue('expected restart refusal')
   call engine%hessian(env,mol,chk,h,failed)
   call check(error,failed,'warm Hessian accepted')
   call engine%destroy()
end subroutine

subroutine calculator_aba(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(TMolecule) :: mol
   type(TRestart) :: chk
   class(TCalculator), allocatable :: calc
   type(scc_results) :: res
   real(wp) :: xyz(3,2),e(3),g(3,2,3),sigma(3,3),gap
   integer :: i
   logical :: failed
   call init(env)
   xyz=0.0_wp
   xyz(1,2)=1.4_wp
   call init(mol,[character(len=1) :: 'H','H'],xyz)
   call newGxTBCalculator(calc,0.01_wp,0.0_wp,250)
   do i=1,3
      mol%xyz(1,2)=merge(1.8_wp,1.4_wp,i==2)
      call calc%singlepoint(env,mol,chk,0,.false.,e(i),g(:,:,i),sigma,gap,res)
      call env%check(failed)
      call check(error,.not.failed.and.res%converged,'cold calculator failed')
      if (allocated(error)) return
   end do
   call check(error,e(1)==e(3).and.all(g(:,:,1)==g(:,:,3)).and.abs(e(2)-e(1))>1.e-4_wp,'A-B-A contamination')
   if (allocated(error)) return
   call calc%singlepoint(env,mol,chk,0,.true.,e(1),g(:,:,1),sigma,gap,res)
   call env%check(failed)
   call check(error,failed.and..not.res%converged,'restart was accepted')
end subroutine

subroutine official(error)
   type(error_type), allocatable, intent(out) :: error
   integer :: u,ios,i
   real(wp) :: worst
   open(newunit=u,file='gxtb-scf.dat',action='read',status='old',iostat=ios)
   call check(error,ios==0)
   if (allocated(error)) return
   worst=0.0_wp
   do i=1,15
      call sample(error,u,worst)
      if (allocated(error)) exit
   end do
   close(u)
   write(*,*) 'SCF maximum absolute energy error (Eh):',worst
end subroutine

subroutine sample(error,u,worst)
   type(error_type), allocatable, intent(out) :: error
   integer, intent(in) :: u
   real(wp), intent(inout) :: worst
   type(TEnvironment) :: env
   type(scf_result) :: r
   type(scf_options) :: opts
   integer :: n,i,j,k,s,steps
   integer, allocatable :: z(:)
   real(wp) :: charge,ref,energy,rms
   real(wp), allocatable :: xyz(:,:),coeff(:,:),density(:,:)
   character(40) :: name
   logical :: failed
   call init(env)
   read(u,*) name,n,charge,opts%uhf,opts%accuracy,opts%temperature,ref,steps
   allocate(z(n),xyz(3,n))
   do i=1,n
      read(u,*) z(i),xyz(:,i)
   end do
   xyz=xyz*aatoau
   call run_gxtb_scf(env,z,xyz,charge,opts,r)
   call env%check(failed)
   k=r%iterations
   write(*,*) trim(name),k,r%energy-ref
   call check(error,.not.failed.and.r%converged.and.k>1.and.abs(r%energy-ref)<=1.e-8_wp)
   if (allocated(error)) return
   worst=max(worst,abs(r%energy-ref))
   call check(error,all(ieee_is_finite(r%energies(:k))).and.all(ieee_is_finite(r%residual(:k))) &
      & .and.all(ieee_is_finite(r%occupations(:,:,:k))).and.r%residual(1)==0.0_wp)
   if (allocated(error)) return
   call check(error,maxval(abs(r%electrons(:,:k)-sum(r%occupations(:,:,:k),dim=1)))<1.e-9_wp)
   if (allocated(error)) return
   if (steps>0) then
      call check(error,k==steps)
      if (allocated(error)) return
      do i=1,steps
         read(u,*) energy,rms
         call check(error,abs(r%energies(i)-energy)<1.e-8_wp.and.abs(r%residual(i)-rms)<1.e-8_wp)
         if (allocated(error)) return
      end do
   end if
   if (name=='p1_water') then
      ! Keep the small noninteger reference population rather than rounding it to eight.
      call check(error,abs(r%electrons(1,k)-7.99999999995016_wp)<1.e-12_wp)
   else if (name=='p1_OH') then
      call check(error,size(r%eps,2)==2.and.abs(r%electrons(1,k)-r%electrons(2,k)-1)<1.e-12_wp)
   else if (name=='H2_3_5000') then
      call check(error,abs(r%occupations(2,1,k)-0.2120976902_wp)<1.e-7_wp.and.r%entropy_term<0.0_wp)
   end if
   if (allocated(error)) return
   do s=1,size(r%eps,2)
      coeff=r%coeff(:,:,s)
      density=coeff
      do j=1,size(coeff,2)
         density(:,j)=coeff(:,j)*r%occupations(j,s,k)
         call check(error,maxval(abs(matmul(r%mixed(:,:,s),coeff(:,j)) &
            & -r%eps(j,s)*matmul(r%overlap,coeff(:,j))))<1.e-9_wp)
         if (allocated(error)) return
      end do
      call check(error,maxval(abs(matmul(density,transpose(coeff))-r%density(:,:,s)))<1.e-10_wp)
      if (allocated(error)) return
   end do
   if (name=='TmDefault') then
      opts%accuracy=0.01_wp
      call run_gxtb_scf(env,z,xyz,charge,opts,r)
      call env%check(failed)
      call check(error,failed.and..not.r%converged.and.r%iterations==250)
   end if
end subroutine

subroutine singular(error)
   type(error_type), allocatable, intent(out) :: error
   real(wp) :: w(2),gram(2,2)
   logical :: ok
   gram=1.0_wp
   call diis_weights(gram,w,ok)
   call check(error,.not.ok.and.all(w==[0.0_wp,1.0_wp]))
   if (allocated(error)) return
   gram=0.0_wp
   gram(1,1)=1.0_wp
   gram(2,2)=3.0_wp
   call diis_weights(gram,w,ok)
   call check(error,ok.and.maxval(abs(w-[0.75_wp,0.25_wp]))<1.e-14_wp)
end subroutine

subroutine invalid(error)
   type(error_type), allocatable, intent(out) :: error
   integer :: i
   real(wp) :: xyz(3,2)
   logical :: failed
   xyz=0.0_wp
   xyz(1,2)=1.4_wp
   do i=1,6
      block
         type(TEnvironment) :: env
         type(scf_options) :: opts
         type(scf_result) :: r
         call init(env)
         opts=scf_options()
         select case(i)
         case(1)
            opts%max_iter=1
         case(2)
            opts%uhf=1
         case(3)
            opts%temperature=-1.0_wp
         case(4)
            opts%accuracy=ieee_value(0.0_wp,ieee_quiet_nan)
         case(5)
            opts%history=0
         case(6)
            opts%damping=1.1_wp
         end select
         call run_gxtb_scf(env,[1,1],xyz,0.0_wp,opts,r)
         call env%check(failed)
         call check(error,failed.and..not.r%converged.and.r%iterations==merge(1,0,i==1))
         if (allocated(error)) return
      end block
   end do
end subroutine

subroutine replay(error)
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(scf_options) :: opts
   type(scf_result) :: r,r2
   type(fixed_geometry) :: state
   real(wp) :: xyz(3,3),e(14),core
   real(wp), allocatable :: f(:,:,:),m(:,:)
   integer :: n,k
   logical :: failed
   call init(env)
   xyz=reshape([0.0_wp,0.0_wp,0.0_wp,0.96_wp,0.0_wp,0.0_wp,-0.24_wp,0.93_wp,0.0_wp],[3,3])*aatoau
   call run_gxtb_scf(env,[8,1,1],xyz,0.0_wp,opts,r)
   call run_gxtb_scf(env,[8,1,1],xyz,0.0_wp,opts,r2)
   call env%check(failed)
   call check(error,.not.failed.and.r%converged.and.r2%converged.and.r%iterations==r2%iterations)
   if (allocated(error)) return
   k=r%iterations
   call check(error,all(r%energies(:k)==r2%energies(:k)).and.all(r%residual(:k)==r2%residual(:k)))
   if (allocated(error)) return
   call prepare_fixed(env,[8,1,1],xyz,0.0_wp,state,n,core)
   allocate(m(n,n),source=0.0_wp)
   call evaluate_fixed(env,state,r%density(:,:,1),m,e,f)
   call env%check(failed)
   call check(error,.not.failed.and.abs(core+sum(e)-r%energy)<1.e-12_wp)
   if (allocated(error)) return
   call check(error,maxval(abs(sum(f(:,:,:6),dim=3)+sum(f(:,:,8:14),dim=3)-r%mixed(:,:,1)))>1.e-10_wp)
end subroutine

! At 7 Angstrom and 300 K, H2 has three distinct restricted fixed points.
! Reconstruct them without DIIS, only for this test. Do not prescribe which
! branch a cold solver on a different BLAS must reach.
subroutine branches(error)
   use xtb_gxtb_fixed, only : initial_fock
   type(error_type), allocatable, intent(out) :: error
   type(TEnvironment) :: env
   type(fixed_geometry) :: state
   real(wp), parameter :: kt=300.0_wp*3.166808578545117e-6_wp
   real(wp), parameter :: bounds(0:3)=[0.0_wp,0.1_wp,0.9_wp,1.0_wp]
   real(wp), parameter :: energies(*)=[-0.853058147033395_wp,-0.846106831675563_wp,-0.853258908842071_wp]
   real(wp) :: xyz(3,2),core,neutral,s,lo,hi,w,delta,p(2,2),m(2,2),h(2,2),gap,e(14),ts
   real(wp), allocatable :: overlap(:,:),f0(:,:),f(:,:,:)
   integer :: n,i,k
   logical :: failed
   call init(env)
   xyz=0.0_wp
   xyz(1,2)=7.0_wp*aatoau
   call prepare_fixed(env,[1,1],xyz,0.0_wp,state,n,core)
   call initial_fock(env,state,overlap,neutral,f0)
   call env%check(failed)
   call check(error,.not.failed.and.n==2)
   if (allocated(error)) return
   s=overlap(1,2)
   m=0.0_wp
   do i=1,3
      lo=bounds(i-1)
      hi=bounds(i)
      do k=1,55
         w=(lo+hi)/2
         ! w is the per-spin occupation of the symmetric orbital, not
         ! necessarily the occupation of the lower-energy orbital.
         p=w/(1+s)+(1-w)/(1-s)*reshape([1,-1,-1,1],[2,2])
         call evaluate_fixed(env,state,p,m,e,f)
         call env%check(failed)
         call check(error,.not.failed)
         if (allocated(error)) return
         h=sum(f(:,:,:6),dim=3)+sum(f(:,:,8:14),dim=3)
         gap=(h(1,1)+h(1,2))/(1+s)-(h(1,1)-h(1,2))/(1-s)
         delta=1/(1+exp(gap/(2*kt)))-w
         if ((delta>0).eqv.(i/=2)) then
            lo=w
         else
            hi=w
         end if
      end do
      ts=4*kt*(w*log(w)+(1-w)*log(1-w))
      call check(error,abs(delta)<1.e-10_wp.and.abs(core+sum(e)+ts-energies(i))<1.e-8_wp)
      if (allocated(error)) return
   end do
end subroutine
end module test_gxtb_scf
