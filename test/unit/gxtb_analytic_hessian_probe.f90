! SPDX-License-Identifier: LGPL-3.0-or-later
!> Compare the analytic g-xTB Hessian with independent cold-SCF finite differences.
program gxtb_analytic_hessian_probe
   use ieee_arithmetic, only : ieee_value,ieee_quiet_nan
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_convert, only : aatoau
   use xtb_type_environment, only : TEnvironment,init
   use xtb_gxtb_scf, only : scf_options,scf_result,run_gxtb_scf
   use xtb_gxtb_gradient, only : run_gxtb_gradient
   use xtb_gxtb_basis, only : gxtb_basis,build_gxtb_basis
   use xtb_gxtb_geometry, only : gxtb_geometry,prepare_gxtb_geometry
   use xtb_gxtb_matrices, only : gxtb_moments,build_gxtb_moments
   use xtb_gxtb_v201, only : ref_occ
   use xtb_gxtb_analytic_hessian, only : analytic_hessian_result,run_gxtb_analytic_hessian
   implicit none
   type(TEnvironment) :: env
   real(wp) :: water(3,3),oxygen(3,2),hcn(3,3)
   call init(env)
   water=reshape([0._wp,0._wp,0._wp,.96_wp,0._wp,0._wp,-.24_wp,.93_wp,0._wp],[3,3])*aatoau
   oxygen=0._wp; oxygen(1,2)=1.21_wp*aatoau
   hcn=reshape([-1.04_wp,.18_wp,-.09_wp,0._wp,0._wp,0._wp,1.15_wp,.04_wp,.08_wp],[3,3])*aatoau
   call probe([8,1,1],water,0,0._wp)
   call probe([8,8],oxygen,2,0._wp)
   call probe([8,1,1],water,0,15000._wp)
   call probe([8,8],oxygen,2,15000._wp)
   call probe([1,6,7],hcn,0,0._wp)
   ! A local AO stencil crosses a primitive screening boundary in methanol.
   ! Without a fixed screening branch the raw asymmetry reaches 6.4e-9.
   call probe([6,8,1,1,1,1],reshape([-.714_wp,0._wp,0._wp,.714_wp,0._wp,0._wp, &
      & -1.08_wp,1.03_wp,0._wp,-1.08_wp,-.515_wp,.89_wp,-1.08_wp,-.515_wp,-.89_wp, &
      & 1.02_wp,.91_wp,0._wp],[3,6])*aatoau,0,0._wp)
contains
   subroutine require(ok,msg)
      logical, intent(in) :: ok
      character(*), intent(in) :: msg
      if (.not.ok) call env%error(msg,'gxtb-analytic-hessian')
      call env%checkpoint('g-xTB analytic Hessian regression failed')
   end subroutine

   !> Re-solve a displaced geometry from a fresh cold SCF and independently sum its dipole.
   subroutine cold(z,xyz,opts,grad,mu)
      integer, intent(in) :: z(:)
      real(wp), intent(in) :: xyz(:,:)
      type(scf_options), intent(in) :: opts
      real(wp), allocatable, intent(out) :: grad(:,:)
      real(wp), intent(out) :: mu(3)
      type(scf_result) :: r
      type(gxtb_geometry) :: g
      type(gxtb_basis) :: b
      type(gxtb_moments) :: ints
      real(wp), allocatable :: p(:,:)
      integer :: i,j,a,k
      call run_gxtb_gradient(env,z,xyz,0._wp,opts,r,grad)
      call env%checkpoint('displaced gradient failed')
      call prepare_gxtb_geometry(env,z,xyz,0._wp,g)
      call env%checkpoint('displaced geometry failed')
      call build_gxtb_basis(env,z,g%q,g%basis_cn,b)
      call env%checkpoint('displaced basis failed')
      call build_gxtb_moments(env,b,xyz,ints)
      call env%checkpoint('displaced moments failed')
      p=sum(r%density,dim=3)
      mu=0._wp
      do k=1,b%nsh
         a=b%shell_atom(k)
         mu=mu+ref_occ(k-b%first_shell(a)+1,z(a))*xyz(:,a)
         do i=b%first_ao(k),b%first_ao(k+1)-1
            do j=1,b%nao
               mu=mu-p(i,j)*(ints%s(i,j)*xyz(:,a)+ints%dipole(i,j,:))
            end do
         end do
      end do
   end subroutine

   subroutine check_failure(ref,bad_tol,bad_iter,nonconverged)
      type(scf_result), intent(in) :: ref
      real(wp), intent(in) :: bad_tol
      integer, intent(in) :: bad_iter
      logical, intent(in) :: nonconverged
      type(TEnvironment) :: bad
      type(scf_result) :: invalid
      type(analytic_hessian_result) :: out
      logical :: failed
      call init(bad)
      if (nonconverged) then
         invalid=ref
         invalid%converged=.false.
         call run_gxtb_analytic_hessian(bad,invalid,out)
      else if (bad_iter>0) then
         call run_gxtb_analytic_hessian(bad,ref,out,tol=1.e-11_wp,max_iter=bad_iter)
      else
         call run_gxtb_analytic_hessian(bad,ref,out,tol=bad_tol)
      end if
      call bad%check(failed)
      call require(failed.and..not.out%converged.and..not.allocated(out%hessian).and. &
         & .not.allocated(out%dipole_derivatives).and..not.allocated(out%iterations).and. &
         & .not.allocated(out%residual).and..not.allocated(out%explicit_part).and. &
         & .not.allocated(out%response_part),'failed analytic Hessian exposed partial output')
   end subroutine

   subroutine check_nonfinite_reference(ref)
      type(scf_result), intent(in) :: ref
      type(TEnvironment) :: bad
      type(scf_result) :: invalid
      type(analytic_hessian_result) :: out
      logical :: failed
      call init(bad)
      invalid=ref
      invalid%coordinates(1,1)=ieee_value(0._wp,ieee_quiet_nan)
      call run_gxtb_analytic_hessian(bad,invalid,out)
      call bad%check(failed)
      call require(failed.and..not.out%converged.and..not.allocated(out%hessian).and. &
         & .not.allocated(out%dipole_derivatives).and..not.allocated(out%explicit_part).and. &
         & .not.allocated(out%response_part),'invalid reference exposed partial output')
   end subroutine

   subroutine probe(z,xyz,uhf,t)
      integer, intent(in) :: z(:),uhf
      real(wp), intent(in) :: xyz(:,:),t
      type(scf_options) :: opts
      type(scf_result) :: ref
      type(analytic_hessian_result) :: a
      real(wp), parameter :: step=0.002_wp
      real(wp), allocatable :: h(:,:),d(:,:),g1(:,:),g2(:,:),fd(:,:),dip(:,:),prev(:,:),old(:,:)
      real(wp) :: dx(3,size(z)),m1(3),m2(3),err,derr,asym,dr
      integer :: k,l,n,i
      n=size(xyz)
      opts%uhf=uhf; opts%temperature=t; opts%accuracy=1.e-7_wp
      opts%occupation_tol=1.e-13_wp
      call run_gxtb_scf(env,z,xyz,0._wp,opts,ref)
      call env%checkpoint('reference SCF failed')
      call run_gxtb_analytic_hessian(env,ref,a,tol=1.e-11_wp)
      call env%checkpoint('analytic Hessian failed')
      call require(a%converged,'missing success status')
      call require(all(shape(a%hessian)==[n,n]).and.all(shape(a%dipole_derivatives)==[3,n]),'wrong output shape')
      call require(size(a%iterations)==n.and.all(a%residual<=1.e-11_wp),'incomplete Krylov diagnostics')
      call require(all(shape(a%explicit_part)==[n,n]).and.all(shape(a%response_part)==[n,n]),'wrong component shape')
      call require(maxval(abs(a%hessian-a%explicit_part-a%response_part))<1.e-12_wp,'Hessian components do not sum')
      call require(a%asymmetry==maxval(abs(a%hessian-transpose(a%hessian))),'raw asymmetry not reported')
      h=a%hessian; d=a%dipole_derivatives
      allocate(fd(n,n),dip(3,n))
      do l=1,2
         dr=step/l
         do k=1,n
            dx=0._wp; dx(mod(k-1,3)+1,(k-1)/3+1)=dr
            call cold(z,xyz+dx,opts,g1,m1)
            call cold(z,xyz-dx,opts,g2,m2)
            fd(:,k)=reshape((g1-g2)/(2*dr),[n])
            dip(:,k)=(m1-m2)/(2*dr)
         end do
         if (l==1) then
            prev=fd; old=dip
         end if
      end do
      err=maxval(abs((4*fd-prev)/3-h)); derr=maxval(abs((4*dip-old)/3-d))
      asym=maxval(abs(h-transpose(h)))
      write(*,'(a,i2,f10.1,4es13.4)') 'uhf T H dip raw-asym explicit+response ',uhf,t,err,derr,asym, &
         & maxval(abs(h-a%explicit_part-a%response_part))
      call require(err<1.e-8_wp.and.derr<1.e-7_wp,'cold-SCF extrapolation mismatch')
      call require(asym<1.e-9_wp.and.a%asymmetry<1.e-9_wp,'raw Hessian asymmetry failed')
      call require(maxval(abs(a%hessian-fd))<1.e-5_wp,'single-step mismatch')
      do i=1,3
         call require(maxval(abs(sum(h(:,i::3),dim=2)))<1.e-8_wp,'nonzero translational curvature')
         call require(maxval(abs(sum(d(:,i::3),dim=2)))<1.e-8_wp,'neutral dipole translation failed')
      end do
      if (uhf/=0.or.t>0._wp) return
      call check_failure(ref,-1._wp,0,.false.)
      call check_failure(ref,ieee_value(0._wp,ieee_quiet_nan),0,.false.)
      call check_failure(ref,0._wp,1,.false.)
      call check_failure(ref,0._wp,0,.true.)
      block
         type(TEnvironment) :: bad
         logical :: failed
         call init(bad)
         ! Reuse a previously successful output with an inconsistent snapshot.
         ref%coordinates(1,1)=ref%coordinates(1,1)+0.01_wp
         call run_gxtb_analytic_hessian(bad,ref,a)
         call bad%check(failed)
         call require(failed.and..not.a%converged.and..not.allocated(a%hessian).and. &
            & .not.allocated(a%dipole_derivatives),'stale reference retained a successful result')
      end block
      call check_nonfinite_reference(ref)
   end subroutine
end program gxtb_analytic_hessian_probe
