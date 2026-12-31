! SPDX-License-Identifier: LGPL-3.0-or-later
!> Independent fixed-density term and symmetric density-derivative checks in Eh.
module test_gxtb_fixed
   use testdrive, only : new_unittest, unittest_type, error_type, check
   use ieee_arithmetic, only : ieee_is_finite,ieee_value,ieee_quiet_nan
   use xtb_gxtb_revd4, only : dispersion_terms
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment,init
   use xtb_gxtb_fixed, only : fixed_geometry,prepare_fixed,evaluate_fixed
   implicit none
   private
   public :: collect_gxtb_fixed
contains
!> Register fixed-density regression.
subroutine collect_gxtb_fixed(testsuite)
   type(unittest_type), allocatable, intent(out) :: testsuite(:)
   testsuite=[new_unittest('axtb-fixed',reference),new_unittest('dispersion-cutoff',cutoff), &
      & new_unittest('invalid-density',invalid)]
end subroutine

subroutine reference(error)
   type(error_type), allocatable, intent(out) :: error
   call dataset(error,'gxtb-fixed.dat',3)
   if (allocated(error)) return
   call dataset(error,'gxtb-fixed-all.dat',105)
end subroutine

subroutine dataset(error,path,last)
   type(error_type), allocatable, intent(out) :: error
   character(len=*), intent(in) :: path
   integer, intent(in) :: last
   integer :: u,ios,i
   real(wp) :: maxima(3)
   maxima=0.0_wp
   open(newunit=u,file=path,action='read',status='old',iostat=ios)
   call check(error,ios==0)
   if (allocated(error)) return
   do i=1,last
      call sample(error,u,maxima,merge(i,0,last==105.and.i<=103))
      if (allocated(error)) then
         write(*,*) path,' failed case ',i
         close(u)
         return
      end if
   end do
   write(*,*) path,' maximum energy, Fock, directional errors:',maxima
   i=-1
   read(u,*,iostat=ios) i
   close(u)
   call check(error,ios==0.and.i==0)
end subroutine

subroutine sample(error,u,maxima,expected_z)
   use xtb_gxtb_fixed, only : fixed_parts,evaluate_parts,assemble_parts
   type(error_type), allocatable, intent(out) :: error
   integer, intent(in) :: u,expected_z
   real(wp), intent(inout) :: maxima(3)
   type(TEnvironment) :: env
   type(fixed_geometry) :: state
   type(fixed_parts) :: parts
   real(wp), allocatable :: raw(:,:,:),base(:,:),mag(:,:)
   real(wp), allocatable :: p(:,:),m(:,:),f(:,:,:),rf(:,:,:),xyz(:,:),v(:,:),fp(:,:,:)
   integer, allocatable :: z(:)
   integer :: n,nat,spin,i,j,k,t,nao,sign
   real(wp) :: charge,re(14),e(14),df(16),de(14),ep(14,-2:2),step,fd(14),tr(14),core,worst
   logical :: failed
   call init(env)
   read(u,*) nat,charge,n,spin
   allocate(z(nat),xyz(3,nat),p(n,n),m(n,n),rf(n,n,16),v(n,n))
   do i=1,nat
      read(u,*) z(i),xyz(:,i)
   end do
   call check(error,expected_z==0.or.z(1)==expected_z)
   if (allocated(error)) return
   read(u,*) re
   do i=1,n
      do j=1,i
         read(u,*) p(i,j),m(i,j),rf(i,j,:)
         p(j,i)=p(i,j)
         m(j,i)=m(i,j)
         rf(j,i,:)=rf(i,j,:)
         v(i,j)=real(mod(13*i+3*j,11)-5,wp)/11
         v(j,i)=v(i,j)
      end do
   end do
   call prepare_fixed(env,z,xyz,charge,state,nao,core)
   call env%check(failed)
   call check(error,.not.failed.and.nao==n.and.(any(m/=0.0_wp).eqv.(spin==1)))
   if (allocated(error)) return
   call evaluate_fixed(env,state,p,m,e,f)
   call env%check(failed)
   call check(error,.not.failed)
   if (allocated(error)) return
   call evaluate_parts(env,state,p,m,ep(:,0),parts)
   call env%check(failed)
   call check(error,.not.failed)
   if (allocated(error)) return
   allocate(raw(n,n,spin+1))
   call assemble_parts(state,parts,raw)
   base=sum(f(:,:,:6),dim=3)+sum(f(:,:,8:14),dim=3)
   mag=f(:,:,7)+f(:,:,15)+f(:,:,16)
   call check(error,all(ep(:,0)==e).and.all(raw(:,:,1)==base+mag))
   if (allocated(error)) return
   if (spin==1) then
      call check(error,all(raw(:,:,2)==base-mag))
      if (allocated(error)) return
   end if
   do k=1,16
      df(k)=maxval(abs(f(:,:,k)-rf(:,:,k)))
      call check(error,maxval(abs(f(:,:,k)-transpose(f(:,:,k))))<1.e-12_wp)
      if (allocated(error)) return
   end do
   de=abs(e-re)
   call check(error,all(ieee_is_finite(rf)).and.all(de<=1.e-9_wp).and.all(df<=1.e-8_wp))
   if (allocated(error)) then
      write(*,'(a,16es11.3)') 'dE ',de
      write(*,'(a,16es11.3)') 'dF ',df
      return
   end if
   ! Perturb alpha and beta separately, including the two spin-dependent
   ! exchange terms and the sign change of the spin-only derivative.
   worst=0.0_wp
   do sign=-1,1,2
      do k=1,14
         tr(k)=sum(f(:,:,k)*v)
      end do
      tr(7)=sign*tr(7)
      tr(13)=tr(13)+sign*sum(f(:,:,15)*v)
      tr(14)=tr(14)+sign*sum(f(:,:,16)*v)
      do t=1,2
         step=2.e-4_wp/t
         do k=-2,2
            if (k==0) cycle
            call evaluate_fixed(env,state,p+k*step*v,m+sign*k*step*v,ep(:,k),fp)
            call env%check(failed)
            call check(error,.not.failed)
            if (allocated(error)) return
         end do
         fd=(ep(:,-2)-8*ep(:,-1)+8*ep(:,1)-ep(:,2))/(12*step)
         worst=max(worst,maxval(abs(fd-tr)))
         call check(error,all(abs(fd-tr)<1.e-8_wp))
         if (allocated(error)) return
      end do
   end do
   maxima=max(maxima,[maxval(de),maxval(df),worst])
   p(1,2)=p(1,2)+0.01_wp
   call evaluate_fixed(env,state,p,m,ep(:,0),fp)
   call env%check(failed)
   call check(error,failed)
end subroutine

subroutine cutoff(error)
   type(error_type), allocatable, intent(out) :: error
   real(wp) :: xyz(3,3),q(3),e(2),pot(3),atm
   xyz=0.0_wp
   q=[0.1_wp,-0.2_wp,0.1_wp]
   xyz(1,2)=50.0_wp
   call dispersion_terms([6,8],xyz(:,:2),q(:2),e,pot(:2))
   call check(error,e(1)<0.0_wp.and.e(2)==0.0_wp.and.any(pot(:2)/=0.0_wp))
   if (allocated(error)) return
   xyz(1,2)=50.000001_wp
   call dispersion_terms([6,8],xyz(:,:2),q(:2),e,pot(:2))
   call check(error,all(e==0.0_wp).and.all(pot(:2)==0.0_wp))
   if (allocated(error)) return
   xyz(1,2)=25.0_wp
   xyz(:,3)=[12.5_wp,8.0_wp,0.0_wp]
   call dispersion_terms([6,8,7],xyz,q,e,pot)
   atm=e(2)
   call dispersion_terms([6,8,7],xyz,-q,e,pot)
   call check(error,atm/=0.0_wp.and.e(2)==atm)
   if (allocated(error)) return
   xyz(1,2)=25.000001_wp
   call dispersion_terms([6,8,7],xyz,q,e,pot)
   call check(error,e(2)==0.0_wp.and.e(1)<0.0_wp)
end subroutine

subroutine invalid(error)
   type(error_type), allocatable, intent(out) :: error
   type(fixed_geometry) :: state
   integer :: i,n
   real(wp) :: xyz(3,1),p(1,1),m(1,1),e(14),core
   real(wp), allocatable :: f(:,:,:)
   logical :: failed
   xyz=0.0_wp
   p=0.0_wp
   m=0.0_wp
   do i=1,3
      block
         type(TEnvironment) :: env
         call init(env)
         if (i==2) then
            call prepare_fixed(env,[1],xyz,0.0_wp,state,n,core)
            call env%check(failed)
            call check(error,.not.failed.and.n==1)
            if (allocated(error)) return
         end if
         if (i==3) m(1,1)=ieee_value(0.0_wp,ieee_quiet_nan)
         if (i==2) then
            call evaluate_fixed(env,state,p(:,:0),m,e,f)
         else
            call evaluate_fixed(env,state,p,m,e,f)
         end if
         call env%check(failed)
         call check(error,failed.and..not.allocated(f))
         if (allocated(error)) return
      end block
   end do
end subroutine
end module test_gxtb_fixed
