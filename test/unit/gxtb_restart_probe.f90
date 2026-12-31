! SPDX-License-Identifier: LGPL-3.0-or-later
!> Check g-xTB SCF snapshot identity, ownership, and seeded gradient reproducibility.
program gxtb_restart_probe
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment,init
   use xtb_gxtb_scf, only : scf_options,scf_result
   use xtb_gxtb_restart, only : gxtb_snapshot
   use xtb_gxtb_gradient, only : run_gxtb_gradient
   implicit none
   type(TEnvironment) :: env
   type(scf_options) :: opts,changed
   type(scf_result) :: res,baseline
   type(gxtb_snapshot) :: snap,copy,snap_a,plus,minus,image1,image2,irc_forward,irc_backward
   integer, parameter :: b6(6)=[5,5,5,5,5,5], h2o(3)=[8,1,1], o2(2)=[8,8]
   real(wp) :: xb6(3,6),xh2o(3,3),xo2(3,2),xa(3,3),xb(3,3),xp(3,2),xm(3,2)
   real(wp) :: e_ref,e_b
   real(wp), allocatable :: grad(:,:),cold_grad(:,:)
   integer :: i

   call init(env)
   opts=scf_options(accuracy=1.e-7_wp)
   xb6=0._wp
   do i=1,6
      xb6(:,i)=[1.18_wp*cos(2._wp*acos(-1._wp)*real(i-1,wp)/6._wp), &
         & 1.18_wp*sin(2._wp*acos(-1._wp)*real(i-1,wp)/6._wp), &
         & 0.12_wp*(-1._wp)**i]
   end do
   ! Establish a B6 snapshot and prove every SCF option participates in identity.
   call run_gxtb_gradient(env,b6,xb6,0._wp,opts,res,grad)
   call env%checkpoint('g-xTB restart probe: B6 reference SCF failed')
   call require(res%converged,'B6 reference did not converge')
   call snap%commit(env,b6,xb6,0._wp,opts,res)
   call env%checkpoint('g-xTB restart probe: B6 snapshot commit failed')
   call require(snap%matches(b6,xb6,0._wp,opts),'B6 snapshot did not match its source')
   call require(snap%compatible(b6,0._wp,opts),'B6 snapshot compatibility failed')
   changed=opts; changed%uhf=1
   call reject_settings(changed)
   changed=opts; changed%max_iter=opts%max_iter+1
   call reject_settings(changed)
   changed=opts; changed%history=opts%history+1
   call reject_settings(changed)
   changed=opts; changed%accuracy=opts%accuracy*1.1_wp
   call reject_settings(changed)
   changed=opts; changed%temperature=opts%temperature+25._wp
   call reject_settings(changed)
   changed=opts; changed%damping=opts%damping+0.01_wp
   call reject_settings(changed)
   changed=opts; changed%occupation_tol=opts%occupation_tol*0.5_wp
   call reject_settings(changed)

   ! A rejected/nonconverged commit must not replace a previously valid snapshot.
   block
      type(TEnvironment) :: bad_env
      type(scf_result) :: bad
      logical :: failed
      call init(bad_env)
      bad%converged=.false.
      call snap%commit(bad_env,b6,xb6,0._wp,opts,bad)
      call bad_env%check(failed)
      call require(failed,'nonconverged snapshot commit was not rejected')
      call require(snap%matches(b6,xb6,0._wp,opts),'failed commit contaminated B6 snapshot')
   end block
   copy=snap
   call snap%clear()
   call require(.not.snap%matches(b6,xb6,0._wp,opts),'clear retained snapshot identity')
   call require(copy%matches(b6,xb6,0._wp,opts),'snapshot copy did not retain identity')
   call copy%read(env,res)
   call env%checkpoint('g-xTB restart probe: copied snapshot read failed')
   call require(res%converged,'snapshot read returned a nonconverged result')
   baseline=res

   ! Closed-shell H2O, open-shell O2, and a finite-temperature O2 case.
   xh2o(:,1)=[0._wp,0._wp,0._wp]
   xh2o(:,2)=[1.43_wp,0._wp,1.10_wp]
   xh2o(:,3)=[-1.43_wp,0._wp,1.10_wp]
   call check_seeded(h2o,xh2o,0._wp,opts,'closed H2O')
   xo2(:,1)=[0._wp,0._wp,-1.15_wp]
   xo2(:,2)=[0._wp,0._wp,1.15_wp]
   changed=opts; changed%uhf=2
   call check_seeded(o2,xo2,0._wp,changed,'open-shell O2')
   changed%temperature=900._wp
   call check_seeded(o2,xo2,0._wp,changed,'thermal O2')

   ! A-B-A replay: seeded A must reproduce its cold energy and gradient.
   xa=xh2o; xb=xa; xb(1,2)=xb(1,2)+0.08_wp
   call cold(h2o,xa,0._wp,opts,e_ref,cold_grad)
   baseline=res
   call snap_a%commit(env,h2o,xa,0._wp,opts,baseline)
   call env%checkpoint('g-xTB restart probe: H2O snapshot commit failed')
   ! A rigid translation beyond the integral cutoff has zero cross overlap.
   ! Copying coefficients, ignoring the seed, or falling back to cold would pass SCF.
   block
      type(TEnvironment) :: rejected
      logical :: failed
      call init(rejected)
      call run_gxtb_gradient(rejected,h2o,xa+100._wp,0._wp,opts,res,grad,seed=snap_a)
      call rejected%check(failed)
      call require(failed.and..not.allocated(grad).and..not.res%converged,'rank loss accepted')
      call require(snap_a%matches(h2o,xa,0._wp,opts),'failed displacement contaminated center')
   end block
   call run_gxtb_gradient(env,h2o,xa,0._wp,opts,res,grad,seed=snap_a)
   call env%checkpoint('g-xTB restart probe: seeded A evaluation failed')
   call require(abs(res%energies(1)-baseline%energies(1))>1.e-8_wp,'same-geometry seed ignored')
   call cold(h2o,xb,0._wp,opts,e_b,grad)
   call require(abs(e_b-e_ref)>1.e-10_wp,'A-B-A intermediate B did not change energy')
   call run_gxtb_gradient(env,h2o,xb,0._wp,opts,res,grad,seed=snap_a)
   call env%checkpoint('project A to B')
   call require(abs(res%energy-e_b)<1.e-8_wp,'projected B changed root')
   call copy%commit(env,h2o,xb,0._wp,opts,res)
   call run_gxtb_gradient(env,h2o,xa,0._wp,opts,res,grad,seed=copy)
   call env%checkpoint('project B to A')
   call require(abs(res%energy-e_ref)<1.e-8_wp.and.maxval(abs(grad-cold_grad))<1.e-7_wp,'B to A drift')
   call require(.not.snap_a%matches(h2o,xb,0._wp,opts),'snapshot matched changed geometry B')
   call run_gxtb_gradient(env,h2o,xa,0._wp,opts,res,grad,seed=snap_a)
   call env%checkpoint('g-xTB restart probe: A-B-A seeded replay failed')
   call require(abs(res%energy-e_ref)<1.e-8_wp,'A-B-A seeded energy differs from cold A')
   call require(maxval(abs(grad-cold_grad))<1.e-7_wp,'A-B-A seeded gradient differs from cold A')
   call require(allocated(res%occupations).and.allocated(res%eps),'A-B-A result lacks orbitals')
   call require(maxval(abs(res%occupations(:,:,res%iterations)- &
      & baseline%occupations(:,:,baseline%iterations)))<1.e-7_wp,'A-B-A occupations differ')
   call require(maxval(abs(res%eps-baseline%eps))<1.e-7_wp,'A-B-A roots differ')

   ! Independent snapshots for reverse-ordered displaced points, path images, and IRC directions.
   xp=xo2; xm=xo2
   xp(3,2)=xp(3,2)+0.015_wp; xm(3,2)=xm(3,2)-0.015_wp
   call save_snapshot(plus,o2,xp,0._wp,changed)
   call save_snapshot(minus,o2,xm,0._wp,changed)
   call require(plus%matches(o2,xp,0._wp,changed).and.minus%matches(o2,xm,0._wp,changed), &
      & 'reverse displacement snapshots are not independent')
   call require(.not.plus%matches(o2,xm,0._wp,changed).and..not.minus%matches(o2,xp,0._wp,changed), &
      & 'reverse displacement snapshots crossed identities')
   image1=plus; image2=minus
   call require(image1%matches(o2,xp,0._wp,changed).and.image2%matches(o2,xm,0._wp,changed), &
      & 'path image snapshots lost their independent states')
   irc_forward=plus; irc_backward=minus
   call require(irc_forward%matches(o2,xp,0._wp,changed).and.irc_backward%matches(o2,xm,0._wp,changed), &
      & 'IRC direction snapshots lost their independent states')
   call raw_fd(h2o,xa,opts,snap_a)
   call save_snapshot(snap,o2,xo2,0._wp,changed)
   call raw_fd(o2,xo2,changed,snap)
   call reverse_pair(snap,snap,'displacements')
   call reverse_pair(image1,image2,'images')
   call reverse_pair(irc_forward,irc_backward,'directions')
   write(*,'(a)') 'gxtb-restart-probe: PASS'

contains
   subroutine require(ok,message)
      logical, intent(in) :: ok
      character(*), intent(in) :: message
      if (.not.ok) call env%error(message,'gxtb-restart-probe')
      call env%checkpoint('g-xTB restart probe failed')
   end subroutine

   subroutine reject_settings(candidate)
      type(scf_options), intent(in) :: candidate
      call require(.not.snap%compatible(b6,0._wp,candidate),'snapshot accepted mismatched SCF settings')
      call require(.not.snap%matches(b6,xb6,0._wp,candidate),'snapshot matched mismatched SCF settings')
   end subroutine

   subroutine cold(z,xyz,charge,settings,energy,g)
      integer, intent(in) :: z(:)
      real(wp), intent(in) :: xyz(:,:),charge
      type(scf_options), intent(in) :: settings
      real(wp), intent(out) :: energy
      real(wp), allocatable, intent(out) :: g(:,:)
      call run_gxtb_gradient(env,z,xyz,charge,settings,res,g)
      call env%checkpoint('g-xTB restart probe: cold gradient failed')
      call require(res%converged,'cold SCF did not converge')
      energy=res%energy
   end subroutine

   subroutine check_seeded(z,xyz,charge,settings,label)
      integer, intent(in) :: z(:)
      real(wp), intent(in) :: xyz(:,:),charge
      type(scf_options), intent(in) :: settings
      character(*), intent(in) :: label
      real(wp) :: energy
      real(wp), allocatable :: g(:,:),reference_gradient(:,:)
      type(gxtb_snapshot) :: local
      type(scf_result) :: reference
      call cold(z,xyz,charge,settings,energy,reference_gradient)
      reference=res
      call local%commit(env,z,xyz,charge,settings,res)
      call env%checkpoint('g-xTB restart probe: '//label//' commit failed')
      call run_gxtb_gradient(env,z,xyz,charge,settings,res,g,seed=local)
      call env%checkpoint('g-xTB restart probe: '//label//' seeded gradient failed')
      call require(abs(res%energy-energy)<1.e-8_wp,label//': seeded energy mismatch')
      call require(maxval(abs(g-reference_gradient))<1.e-7_wp,label//': seeded gradient mismatch')
      call require(maxval(abs(res%occupations(:,:,res%iterations)- &
         & reference%occupations(:,:,reference%iterations)))<1.e-7_wp,label//': occupations mismatch')
      call require(maxval(abs(res%eps-reference%eps))<1.e-7_wp,label//': roots mismatch')
   end subroutine

   subroutine raw_fd(z,x,settings,center)
      integer, intent(in) :: z(:)
      real(wp), intent(in) :: x(:,:)
      type(scf_options), intent(in) :: settings
      type(gxtb_snapshot), intent(in) :: center
      real(wp) :: displaced(3,size(z)),e,delta(3,size(z),2),worst
      real(wp), allocatable :: g(:,:),gc(:,:)
      integer :: a,i,j
      worst=0._wp
      do a=1,size(z)
         do i=1,3
            do j=1,2
               displaced=x
               displaced(i,a)=x(i,a)+(2*j-3)*0.005_wp
               call cold(z,displaced,0._wp,settings,e,gc)
               call run_gxtb_gradient(env,z,displaced,0._wp,settings,res,g,seed=center)
               call env%checkpoint('pinned FD column failed')
               call require(abs(res%energy-e)<1.e-8_wp,'FD energy drift')
               delta(:,:,j)=g-gc
            end do
            worst=max(worst,maxval(abs(delta(:,:,2)-delta(:,:,1)))/0.01_wp)
         end do
      end do
      write(*,'(a,es14.6)') 'max raw pinned FD drift Eh/bohr^2: ',worst
      call require(worst<=1.e-8_wp,'unsymmetrized FD drift')
   end subroutine

   subroutine reverse_pair(left,right,label)
      type(gxtb_snapshot), intent(in) :: left,right
      character(*), intent(in) :: label
      real(wp) :: x(3,2),e(2),gref(3,2,2),ec
      real(wp), allocatable :: g(:,:),gc(:,:)
      integer :: j,k
      do j=1,4
         k=merge(1,2,j==1.or.j==4)
         x=merge(xp,xm,k==1)
         call cold(o2,x,0._wp,changed,ec,gc)
         if (k==1) then
            call run_gxtb_gradient(env,o2,x,0._wp,changed,res,g,seed=right)
         else
            call run_gxtb_gradient(env,o2,x,0._wp,changed,res,g,seed=left)
         end if
         call env%checkpoint('reverse '//label)
         call require(abs(res%energy-ec)<1.e-8_wp.and.maxval(abs(g-gc))<1.e-7_wp,label//' cold mismatch')
         if (j<=2) then
            e(k)=res%energy; gref(:,:,k)=g
         else
            call require(res%energy==e(k).and.all(g==gref(:,:,k)),label//' order dependence')
         end if
      end do
   end subroutine

   subroutine save_snapshot(target,z,xyz,charge,settings)
      type(gxtb_snapshot), intent(inout) :: target
      integer, intent(in) :: z(:)
      real(wp), intent(in) :: xyz(:,:),charge
      type(scf_options), intent(in) :: settings
      real(wp), allocatable :: g(:,:)
      call run_gxtb_gradient(env,z,xyz,charge,settings,res,g)
      call env%checkpoint('g-xTB restart probe: snapshot source SCF failed')
      call target%commit(env,z,xyz,charge,settings,res)
      call env%checkpoint('g-xTB restart probe: snapshot commit failed')
   end subroutine
end program gxtb_restart_probe
