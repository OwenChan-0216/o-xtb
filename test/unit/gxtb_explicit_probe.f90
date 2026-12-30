! SPDX-License-Identifier: LGPL-3.0-or-later
!> Independently check the explicit fixed-density mixed Cartesian derivative.
program gxtb_explicit_probe
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment,init
   use xtb_gxtb_fixed, only : fixed_geometry,prepare_fixed,evaluate_fixed,initial_fock
   use xtb_gxtb_gradient, only : gradient_functional
   use xtb_gxtb_explicit, only : explicit_mixed,response_cross,explicit_workspace
   use xtb_gxtb_tangent, only : fixed_tangent
   implicit none
   type(TEnvironment) :: env
   real(wp) :: x3(3,3),x4(3,4),x5(3,5)
   call init(env)
   x3=reshape([0._wp,0._wp,0._wp,1.37_wp,0.12_wp,0.03_wp,-0.29_wp,1.28_wp,0.17_wp],[3,3])
   x4=reshape([0._wp,0._wp,0._wp,1.31_wp,0.14_wp,0.05_wp,-0.34_wp,1.26_wp,0.11_wp, &
      & 0.27_wp,-0.39_wp,1.22_wp],[3,4])
   call check_case([8,1,1],x3,0.15_wp,1)
   call check_case([6,7,1,1],x4,-0.20_wp,2)
   call check_case([8,1,1],x3,0.15_wp,2)
   ! Compressed, high-curvature held-out case (bohr), not an equilibrium structure.
   x5=reshape([0._wp,0._wp,0._wp,1.42_wp,0.08_wp,0.11_wp,-0.61_wp,1.37_wp,0.22_wp, &
      & -0.38_wp,-0.52_wp,1.29_wp,0.33_wp,0.41_wp,-0.77_wp],[3,5])
   call check_case([7,6,1,1,1],x5,0.37_wp,2)
   call check_case([7,6,1,1,1],x5,-0.24_wp,1)
   write(*,'(a)') 'gxtb-explicit-probe: PASS'
contains
   subroutine require(ok,msg)
      logical, intent(in) :: ok
      character(*), intent(in) :: msg
      if (.not.ok) call env%error(msg,'gxtb-explicit-probe')
      call env%checkpoint('g-xTB explicit mixed regression failed')
   end subroutine

   subroutine check_case(z,xyz,charge,ns)
      integer, intent(in) :: z(:),ns
      real(wp), intent(in) :: xyz(:,:),charge
      type(fixed_geometry) :: state
      type(explicit_workspace) :: cache
      integer :: nao,i,j,s
      real(wp) :: core,dx(3,size(z)),dy(3,size(z)),terms(8),reverse(8),trans(8),fd(8),dx2(3,size(z)),dy2(3,size(z))
      real(wp) :: table(9,4),h,gfd,shift(3),cross,oracle
      real(wp), allocatable :: density(:,:,:),weighted(:,:,:),a(:,:),p(:,:),m(:,:)
      real(wp), allocatable :: sx(:,:),parts(:,:,:),dp(:,:,:),dw(:,:,:),gp(:,:),gm(:,:)
      real(wp), parameter :: delta=1.e-4_wp
      logical :: failed
      call prepare_fixed(env,z,xyz,charge,state,nao,core)
      call env%check(failed)
      call require(.not.failed.and.nao>0,'fixed geometry preparation failed')
      if (failed.or.nao<=0) return
      allocate(density(nao,nao,ns),weighted(nao,nao,ns),a(nao,nao),p(nao,nao),m(nao,nao))
      do s=1,ns
         do j=1,nao
            do i=1,j
               density(i,j,s)=0.0015_wp*real(mod(3*i+5*j+7*s,11)-5,wp)
               density(j,i,s)=density(i,j,s)
               a(i,j)=0.002_wp*real(mod(7*i+2*j+3*s,9)-4,wp)
               a(j,i)=a(i,j)
            end do
         end do
         weighted(:,:,s)=matmul(a,transpose(a))
      end do
      weighted=weighted/(20._wp*real(ns,wp))
      p=sum(density,dim=3); m=0._wp
      if (ns==2) m=density(:,:,1)-density(:,:,2)
      do i=1,size(z)
         dx(:,i)=[0.07_wp*real(i,wp),-0.025_wp*real(i+1,wp),0.018_wp*real(2*i-1,wp)]
         dy(:,i)=[-0.021_wp*real(i+2,wp),0.043_wp*real(2*i,wp),0.013_wp*real(i-1,wp)]
      end do
      call explicit_mixed(env,z,xyz,charge,density,weighted,dx,dy,terms)
      call env%check(failed)
      call require(.not.failed.and.all(ieee_is_finite(terms)),'explicit mixed evaluation failed')
      if (failed) return
      ! Exercise cache reuse and each input-dependent invalidation against the
      ! uncached implementation in both spin layouts.
      block
         real(wp) :: moved(3,size(z))
         call compare_cache(z,xyz,charge,density,weighted,dx,dy,cache,terms,'initial')
         call compare_cache(z,xyz,charge,density,weighted,dx,dy,cache,terms,'reuse')
         dx2=1.17_wp*dx
         call compare_cache(z,xyz,charge,density,weighted,dx2,dy,cache,terms,'changed dx')
         dy2=0.83_wp*dy
         call compare_cache(z,xyz,charge,density,weighted,dx,dy2,cache,terms,'changed dy')
         moved=xyz
         moved(:,1)=moved(:,1)+[0.031_wp,-0.017_wp,0.023_wp]
         call compare_cache(z,moved,charge,density,weighted,dx,dy2,cache,terms,'changed xyz')
         call compare_cache(z,xyz,charge,density,weighted,dx,dy,cache,terms,'restore')
         a=0._wp
         do i=1,nao
            a(i,i)=0.002_wp*real(i,wp)
         end do
         call compare_cache(z,xyz,charge,density+spread(a,3,ns),weighted,dx,dy,cache,terms,'changed density')
         call compare_cache(z,xyz,charge,density,weighted,dy,dx,cache,terms,'swapped directions')
      end block
      ! Remove h^2, h^4 and h^6 errors. Energy differences lose precision
      ! sooner than gradients; use a larger base displacement for them.
      do i=1,4
         h=0.008_wp/2**(i-1)
         call mixed_fd(z,xyz,charge,p,m,weighted,dx,dy,h,table(:8,i))
         call gradient_fd(z,xyz,charge,density,weighted,dx,dy,h/4,table(9,i))
      end do
      do j=1,3
         do i=1,4-j
            table(:,i)=(4**j*table(:,i+1)-table(:,i))/(4**j-1)
         end do
      end do
      fd=table(:8,1); gfd=table(9,1)
      call require(abs(fd(1)-terms(1))<2.e-8_wp.and.maxval(abs(fd(2:)-terms(2:)))<1.e-9_wp, &
         & 'termwise mixed finite difference mismatch')
      call require(abs(sum(terms)-gfd)<1.e-9_wp,'mixed terms do not sum to gradient difference')
      ! Independent Maxwell relation: perturb only the supplied electronic
      ! variables in the analytic gradient, including an independent Pulay term.
      dp=3*density; dw=100*weighted-density
      call fixed_tangent(env,z,xyz,charge,p,m,dx,sx,parts)
      call env%checkpoint('nuclear perturbation failed')
      call response_cross(env,parts,sx,dp,dw,cross)
      call env%checkpoint('response contraction failed')
      call gradient_functional(env,z,xyz,charge,density+delta*dp,weighted+delta*dw,gp)
      call env%checkpoint('positive electronic displacement failed')
      call gradient_functional(env,z,xyz,charge,density-delta*dp,weighted-delta*dw,gm)
      call env%checkpoint('negative electronic displacement failed')
      oracle=sum((gp-gm)*dx)/(2*delta)
      write(*,'(a,3es12.4)') 'max term, explicit, cross errors ',maxval(abs(fd-terms)),abs(sum(terms)-gfd),abs(cross-oracle)
      call require(abs(cross-oracle)<1.e-9_wp,'response contraction mismatch')
      call explicit_mixed(env,z,xyz,charge,density,weighted,dy,dx,reverse)
      call env%check(failed)
      call require(.not.failed.and.maxval(abs(reverse-terms))<3.e-8_wp,'mixed derivative direction symmetry')
      shift=[2.1_wp,-0.7_wp,0.4_wp]
      call explicit_mixed(env,z,xyz+spread(shift,2,size(z)),charge,density,weighted,dx,dy,trans)
      call env%check(failed)
      call require(.not.failed.and.maxval(abs(trans-terms))<3.e-8_wp,'translation invariance')
      block
         type(TEnvironment) :: bad
         real(wp) :: malformed(3,1),out(8)
         call init(bad)
         malformed=0._wp
         call explicit_mixed(bad,z,xyz,charge,density,weighted,malformed,dy,out)
         call bad%check(failed)
         call require(failed,'invalid explicit mixed direction was accepted')
      end block
   end subroutine

   subroutine compare_cache(z,xyz,charge,density,weighted,dx,dy,cache,reference,label)
      integer, intent(in) :: z(:)
      real(wp), intent(in) :: xyz(:,:),charge,density(:,:,:),weighted(:,:,:),dx(:,:),dy(:,:),reference(8)
      type(explicit_workspace), intent(inout) :: cache
      character(*), intent(in) :: label
      real(wp) :: uncached(8),cached(8)
      logical :: failed
      call explicit_mixed(env,z,xyz,charge,density,weighted,dx,dy,uncached)
      call env%check(failed)
      call require(.not.failed.and.all(ieee_is_finite(uncached)),label//': uncached evaluation failed')
      if (failed) return
      call explicit_mixed(env,z,xyz,charge,density,weighted,dx,dy,cached,cache=cache)
      call env%check(failed)
      call require(.not.failed.and.all(ieee_is_finite(cached)),label//': cached evaluation failed')
      if (failed) return
      call require(maxval(abs(cached-uncached))<1.e-12_wp,label//': cached terms differ from uncached')
      if (label=='reuse') call require(maxval(abs(cached-reference))<1.e-12_wp,'cache reuse changed terms')
   end subroutine

   subroutine gradient_fd(z,xyz,charge,density,weighted,dx,dy,h,value)
      integer, intent(in) :: z(:)
      real(wp), intent(in) :: xyz(:,:),charge,density(:,:,:),weighted(:,:,:),dx(:,:),dy(:,:),h
      real(wp), intent(out) :: value
      real(wp), allocatable :: gp(:,:),gm(:,:)
      logical :: failed
      call gradient_functional(env,z,xyz+h*dx,charge,density,weighted,gp)
      call env%check(failed); call require(.not.failed,'positive gradient displacement failed')
      call gradient_functional(env,z,xyz-h*dx,charge,density,weighted,gm)
      call env%check(failed); call require(.not.failed,'negative gradient displacement failed')
      value=sum((gp-gm)*dy)/(2._wp*h)
   end subroutine

   subroutine mixed_fd(z,xyz,charge,p,m,w,dx,dy,h,result)
      integer, intent(in) :: z(:)
      real(wp), intent(in) :: xyz(:,:),charge,p(:,:),m(:,:),w(:,:,:),dx(:,:),dy(:,:),h
      real(wp), intent(out) :: result(8)
      real(wp) :: epp(8),epm(8),emp(8),emm(8)
      call fixed_values(z,xyz+h*dx+h*dy,charge,p,m,w,epp)
      call fixed_values(z,xyz+h*dx-h*dy,charge,p,m,w,epm)
      call fixed_values(z,xyz-h*dx+h*dy,charge,p,m,w,emp)
      call fixed_values(z,xyz-h*dx-h*dy,charge,p,m,w,emm)
      result=(epp-epm-emp+emm)/(4._wp*h*h)
   end subroutine

   subroutine fixed_values(z,xyz,charge,p,m,w,values)
      integer, intent(in) :: z(:)
      real(wp), intent(in) :: xyz(:,:),charge,p(:,:),m(:,:),w(:,:,:)
      real(wp), intent(out) :: values(8)
      type(fixed_geometry) :: st
      integer :: n
      real(wp) :: core,e(14),neutral
      real(wp), allocatable :: f(:,:,:),overlap(:,:),fock(:,:)
      logical :: failed
      call prepare_fixed(env,z,xyz,charge,st,n,core)
      call env%check(failed); call require(.not.failed,'displaced preparation failed')
      call evaluate_fixed(env,st,p,m,e,f)
      call env%check(failed); call require(.not.failed,'displaced fixed evaluation failed')
      call initial_fock(env,st,overlap,neutral,fock)
      call env%check(failed); call require(.not.failed,'displaced overlap evaluation failed')
      values=[sum(e(:7)),e(9),e(8),e(10),e(13),e(14),sum(e(11:12)), &
         & -sum(sum(w,dim=3)*overlap)]
   end subroutine
end program gxtb_explicit_probe
