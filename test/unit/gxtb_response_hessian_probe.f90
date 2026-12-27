! SPDX-License-Identifier: LGPL-3.0-or-later
!> Compare every raw response column with reconverged cold-SCF gradients
!> and molecular dipoles. Neither projection nor symmetrization can hide errors.
program gxtb_response_hessian_probe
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
   use xtb_gxtb_response_hessian, only : response_hessian_result,run_gxtb_response_hessian
   implicit none
   type(TEnvironment) :: env
   real(wp) :: water(3,3),oxygen(3,2)
   call init(env)
   water=reshape([0._wp,0._wp,0._wp,.96_wp,0._wp,0._wp,-.24_wp,.93_wp,0._wp],[3,3])*aatoau
   oxygen=0._wp; oxygen(1,2)=1.21_wp*aatoau
   call probe([8,1,1],water,0,0._wp)
   call probe([8,8],oxygen,2,0._wp)
   call probe([8,1,1],water,0,15000._wp)
   call probe([8,8],oxygen,2,15000._wp)
   ! Bent HCN, away from a stationary point and the Cartesian axes.
   call probe([1,6,7],reshape([-1.04_wp,.18_wp,-.09_wp,0._wp,0._wp,0._wp, &
      & 1.15_wp,.04_wp,.08_wp],[3,3])*aatoau,0,0._wp)
contains
   subroutine require(ok,msg)
      logical, intent(in) :: ok
      character(*), intent(in) :: msg
      if (.not.ok) call env%error(msg,'gxtb-response-hessian')
      call env%checkpoint('g-xTB response Hessian regression failed')
   end subroutine

   !> Independent dipole sum from the AO density, overlap and local dipole integrals (e bohr).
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

   subroutine probe(z,xyz,uhf,t)
      integer, intent(in) :: z(:),uhf
      real(wp), intent(in) :: xyz(:,:),t
      type(scf_options) :: opts
      type(scf_result) :: ref
      type(response_hessian_result) :: a,b
      real(wp), parameter :: step=0.002_wp
      real(wp), allocatable :: h(:,:),d(:,:),g1(:,:),g2(:,:),fd(:,:),dip(:,:),prev(:,:),old(:,:)
      real(wp) :: dx(3,size(z)),m1(3),m2(3),err,derr,asym,dr,acoustic
      integer :: i,k,l,n
      logical :: failed
      n=size(xyz)
      opts%uhf=uhf; opts%temperature=t; opts%accuracy=1.e-7_wp
      ! Thermal FD of reconverged SCFs amplifies a residual electron-count
      ! error. Solve the same Fermi equation tightly on both paths.
      opts%occupation_tol=1.e-13_wp
      call run_gxtb_scf(env,z,xyz,0._wp,opts,ref)
      call env%checkpoint('reference SCF failed')
      call run_gxtb_response_hessian(env,ref,step,a,tol=1.e-11_wp)
      call env%checkpoint('response at full step failed')
      call run_gxtb_response_hessian(env,ref,step/2,b,tol=1.e-11_wp)
      call env%checkpoint('response at half step failed')
      call require(a%converged.and.b%converged,'missing success status')
      call require(all(shape(b%hessian)==[n,n]).and.all(shape(b%dipole_derivatives)==[3,n]),'wrong output shape')
      call require(size(b%iterations)==n.and.all(b%residual<=1.e-11_wp),'incomplete Krylov diagnostics')
      call require(b%asymmetry==maxval(abs(b%hessian-transpose(b%hessian))),'raw asymmetry not reported')
      h=(4*b%hessian-a%hessian)/3
      d=(4*b%dipole_derivatives-a%dipole_derivatives)/3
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
      asym=maxval(abs(h-transpose(h))); acoustic=0._wp
      do i=1,3
         acoustic=max(acoustic,maxval(abs(sum(h(:,i::3),dim=2))),maxval(abs(sum(d(:,i::3),dim=2))))
      end do
      write(*,'(a,i2,f10.1,6es13.4)') 'uhf T H dip asym translation raw-asym coarse/fine ', &
         & uhf,t,err,derr,asym,acoustic,b%asymmetry,maxval(abs(a%hessian-b%hessian))
      call require(err<1.e-8_wp.and.derr<1.e-7_wp,'cold-SCF extrapolation mismatch')
      call require(asym<1.e-9_wp.and.acoustic<1.e-8_wp,'raw matrix invariants failed')
      call require(maxval(abs(b%hessian-fd))<1.e-5_wp,'single-step mismatch')
      if (uhf/=0.or.t>0._wp) return
      do i=1,4
         block
            type(TEnvironment) :: bad
            call init(bad)
            select case(i)
            case(1)
               call run_gxtb_response_hessian(bad,ref,0._wp,b)
            case(2)
               call run_gxtb_response_hessian(bad,ref,ieee_value(0._wp,ieee_quiet_nan),b)
            case(3)
               call run_gxtb_response_hessian(bad,ref,step,b,max_iter=1)
            case(4)
               ref%converged=.false.
               call run_gxtb_response_hessian(bad,ref,step,b)
            end select
            call bad%check(failed)
            call require(failed.and..not.b%converged.and..not.allocated(b%hessian).and. &
               & .not.allocated(b%dipole_derivatives).and..not.allocated(b%iterations),'failed Hessian exposed data')
         end block
      end do
   end subroutine
end program
