! SPDX-License-Identifier: LGPL-3.0-or-later
!> Check Cartesian derivatives of the g-xTB overlap and fixed-density Fock terms.
program gxtb_tangent_probe
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment, init
   use xtb_gxtb_fixed, only : fixed_geometry, prepare_fixed, initial_fock, evaluate_fixed
   use xtb_gxtb_tangent, only : fixed_tangent
   implicit none
   type(TEnvironment) :: env
   integer, parameter :: z1(3)=[8,1,1],z2(3)=[14,1,1],z3(4)=[6,7,1,1]
   real(wp), parameter :: x1(3,3)=reshape([ &
      0._wp,0._wp,0._wp,1.43_wp,0.10_wp,0._wp,-0.36_wp,1.37_wp,0.08_wp],[3,3])
   real(wp), parameter :: x2(3,3)=reshape([ &
      0._wp,0._wp,0._wp,1.48_wp,0.13_wp,0.02_wp,-0.31_wp,1.41_wp,0.11_wp],[3,3])
   real(wp), parameter :: x3(3,4)=reshape([ &
      0._wp,0._wp,0._wp,1.20_wp,0.11_wp,0.02_wp,-0.28_wp,1.31_wp,0.07_wp, &
      0.33_wp,-0.42_wp,1.19_wp],[3,4])
   call init(env)
   call molecule_case(z1,x1,0.25_wp)
   call molecule_case(z2,x2,-0.15_wp)
   call molecule_case(z3,x3,0.40_wp)
   write(*,'(a)') 'gxtb-tangent-probe: PASS'
contains

subroutine require(ok,message)
   logical, intent(in) :: ok
   character(len=*), intent(in) :: message
   if (.not.ok) call env%error(message,'gxtb-tangent-probe')
   call env%checkpoint('g-xTB tangent regression failed')
end subroutine

subroutine molecule_case(z,xyz,charge)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge
   type(fixed_geometry) :: state
   real(wp), allocatable :: s(:,:),fock(:,:),p(:,:),m(:,:),ds(:,:),df(:,:,:), &
      ds2(:,:),df2(:,:,:),ds3(:,:),df3(:,:,:),s2p(:,:),s2m(:,:),s1p(:,:),s1m(:,:), &
      f2p(:,:,:),f2m(:,:,:),f1p(:,:,:),f1m(:,:,:)
   real(wp) :: core,neutral,dx(3,size(z)),dy(3,size(z)),direction(3,size(z)),step,max_s,max_f
   real(wp), allocatable :: fd_s(:,:)
   integer :: n,i,j,k,nao
   logical :: failed
   real(wp), parameter :: steps(2)=[4.e-3_wp,2.e-3_wp]

   call prepare_fixed(env,z,xyz,charge,state,nao,core)
   call env%check(failed)
   call require(.not.failed.and.nao>0,'prepare_fixed failed')
   if (failed.or.nao<=0) return
   call initial_fock(env,state,s,neutral,fock)
   call env%check(failed)
   call require(.not.failed,'initial_fock failed')
   if (failed) return
   n=nao
   allocate(p(n,n),m(n,n),fd_s(n,n))
   do j=1,n
      do i=1,j
         p(i,j)=0.012_wp*real(mod(7*i+3*j,13)-6,wp)
         m(i,j)=0.004_wp*real(mod(5*i+11*j,9)-4,wp)
         p(j,i)=p(i,j); m(j,i)=m(i,j)
      end do
   end do
   do i=1,size(z)
      dx(:,i)=[0.07_wp*real(i,wp),-0.03_wp*real(i+1,wp),0.02_wp*real(2*i-1,wp)]
      dy(:,i)=[-0.02_wp*real(i+2,wp),0.05_wp*real(2*i,wp),0.01_wp*real(i-1,wp)]
   end do
   call fixed_tangent(env,z,xyz,charge,p,m,dx,ds,df)
   call env%check(failed)
   call require(.not.failed.and.all(shape(ds)==[n,n]).and.all(shape(df)==[n,n,16]), &
      & 'fixed_tangent failed or returned wrong shapes')
   if (failed) return

   max_s=0._wp; max_f=0._wp
   do k=1,size(steps)
      step=steps(k)
      call values_at(z,xyz+2._wp*step*dx,charge,p,m,s2p,f2p)
      call values_at(z,xyz-2._wp*step*dx,charge,p,m,s2m,f2m)
      call values_at(z,xyz+step*dx,charge,p,m,s1p,f1p)
      call values_at(z,xyz-step*dx,charge,p,m,s1m,f1m)
      fd_s=(s2m-8._wp*s1m+8._wp*s1p-s2p)/(12._wp*step)
      max_s=max(max_s,maxval(abs(fd_s-ds)))
      call require(maxval(abs(fd_s-ds))<2.e-10_wp,'fourth-order overlap difference mismatch')
      do j=1,16
         max_f=max(max_f,maxval(abs((f2m(:,:,j)-8._wp*f1m(:,:,j)+ &
            & 8._wp*f1p(:,:,j)-f2p(:,:,j))/(12._wp*step)-df(:,:,j))))
      end do
      call require(max_f<2.e-10_wp,'fourth-order Fock difference mismatch')
   end do
   write(*,'(a,i0,a,2es11.3)') 'first Z=',z(1),' max overlap/Fock error ',max_s,max_f

   direction=dx+dy
   call fixed_tangent(env,z,xyz,charge,p,m,dy,ds2,df2)
   call env%check(failed)
   call require(.not.failed,'tangent call for second direction failed')
   call fixed_tangent(env,z,xyz,charge,p,m,direction,ds3,df3)
   call env%check(failed)
   call require(.not.failed.and.maxval(abs(ds3-ds-ds2))<2.e-10_wp &
      & .and.maxval(abs(df3-df-df2))<2.e-9_wp,'tangent is not direction-additive')

   direction(1,:)=0.13_wp; direction(2,:)=-0.07_wp; direction(3,:)=0.04_wp
   call fixed_tangent(env,z,xyz,charge,p,m,direction,ds2,df2)
   call env%check(failed)
   call require(.not.failed.and.maxval(abs(ds2))<2.e-10_wp &
      & .and.maxval(abs(df2))<2.e-8_wp,'rigid translation has nonzero derivative')

   block
      type(TEnvironment) :: bad
      call init(bad)
      call fixed_tangent(bad,z,xyz,charge,p,m,reshape([0._wp],[1,1]),ds2,df2)
      call bad%check(failed)
      call require(failed.and..not.allocated(ds2).and..not.allocated(df2),'malformed direction exposed output')
   end block
end subroutine

subroutine values_at(z,xyz,charge,p,m,s,f)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge,p(:,:),m(:,:)
   real(wp), allocatable, intent(out) :: s(:,:),f(:,:,:)
   type(fixed_geometry) :: state
   real(wp), allocatable :: overlap(:,:),initial(:,:),terms(:,:,:)
   real(wp) :: core,neutral,e(14)
   integer :: nao
   logical :: failed
   call prepare_fixed(env,z,xyz,charge,state,nao,core)
   call env%check(failed)
   call require(.not.failed,'displaced prepare_fixed failed')
   if (failed) return
   call initial_fock(env,state,overlap,neutral,initial)
   call env%check(failed)
   call require(.not.failed,'displaced initial_fock failed')
   if (failed) return
   call evaluate_fixed(env,state,p,m,e,terms)
   call env%check(failed)
   call require(.not.failed,'displaced evaluate_fixed failed')
   if (failed) return
   s=overlap
   f=terms
end subroutine

end program gxtb_tangent_probe
