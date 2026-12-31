! SPDX-License-Identifier: LGPL-3.0-or-later
!> Real spherical q-vSZP moments in the g-xTB 2.0.1 convention (axtb 296b286,
!> integrals.rs). Cartesian Obara-Saika recurrence supplied by xtb_intgrad.
module xtb_gxtb_integrals
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment
   use xtb_intgrad, only : get_multiints, get_grad_multiint
   use xtb_gxtb_basis, only : gxtb_cgto, gxtb_intcut
   use xtb_gxtb_parameters, only : gxtb_max_prim
   implicit none
   private
   public :: gxtb_shell_pair
   integer, parameter :: maxcart=10, maxsph=7, nprim=gxtb_max_prim
   real(wp), parameter :: origin(3)=0.0_wp

contains

! Rows are real harmonics m=-l..l; columns follow xtb_intgrad's Cartesian
! monomials. Mixed monomial normalization is included in these coefficients.
pure subroutine harmonics(l,t)
   integer, intent(in) :: l
   real(wp), intent(out) :: t(maxsph,maxcart)
   real(wp), parameter :: a=sqrt(3.0_wp), b=sqrt(5.0_wp/8), u=sqrt(3.0_wp/8), p=sqrt(15.0_wp)
   t = 0.0_wp
   select case(l)
   case(0)
      t(1,1) = 1.0_wp
   case(1) ! y, z, x
      t(1,2) = 1.0_wp
      t(2,3) = 1.0_wp
      t(3,1) = 1.0_wp
   case(2) ! xx yy zz xy xz yz
      t(1,4) = a
      t(2,6) = a
      t(3,1:3) = [-0.5_wp,-0.5_wp,1.0_wp]
      t(4,5) = a
      t(5,1:2) = [a,-a]/2
   case(3) ! xxx yyy zzz xxy xxz xyy yyz xzz yzz xyz
      t(1,[4,2]) = [3*b,-b]
      t(2,10) = p
      t(3,[4,2,9]) = [-u,-u,4*u]
      t(4,[5,7,3]) = [-1.5_wp,-1.5_wp,1.0_wp]
      t(5,[1,6,8]) = [-u,-u,4*u]
      t(6,[5,7]) = [p,-p]/2
      t(7,[1,6]) = [b,-3*b]
   end select
end subroutine harmonics

! Apply both sparse transforms to all ten components. Cartesian storage is
! (moment,j,i); the public block uses (moment,i,j), with i the moment origin.
pure subroutine project(cart,ti,tj,out)
   real(wp), intent(in) :: cart(:,:,:), ti(:,:), tj(:,:)
   real(wp), intent(out) :: out(10,maxsph,maxsph)
   integer :: i,j,k
   real(wp) :: work(10,maxsph,maxcart), v(10), tr
   work = 0.0_wp
   out = 0.0_wp
   do i=1,size(ti,1)
      do k=1,size(ti,2)
         if (ti(i,k)==0.0_wp) cycle
         do j=1,size(tj,2)
            work(:,i,j) = work(:,i,j)+ti(i,k)*cart(:,j,k)
         end do
      end do
   end do
   do j=1,size(tj,1)
      do i=1,size(ti,1)
         v = 0.0_wp
         do k=1,size(tj,2)
            if (tj(j,k)/=0.0_wp) v = v+tj(j,k)*work(:,i,k)
         end do
         out(1:4,i,j) = v(1:4)
         tr = 0.5_wp*sum(v(5:7))
         out(5:10,i,j) = 1.5_wp*v([5,8,6,9,10,7])
         out([5,7,10],i,j) = out([5,7,10],i,j)-tr
      end do
   end do
end subroutine project

!> Ordered contracted pair, vec = Ri-Rj (bohr), moments about Ri. Components:
!> S, Dx,Dy,Dz (bohr), traceless Qxx,Qxy,Qyy,Qxz,Qyz,Qzz (bohr^2).
!> dr(:,:,:,k) is d/dRi(k) including the moving origin at fixed charges;
!> d/dRj is its negative. dqi and dqj are independent q_eff partials (per e).
!> Unused rows/columns are zero. Only primitive screening applies here.
subroutine gxtb_shell_pair(env,ci,cj,vec,block,dr,dqi,dqj,screen_r2,overlap)
   type(TEnvironment), intent(inout) :: env
   type(gxtb_cgto), intent(in) :: ci,cj
   real(wp), intent(in) :: vec(3)
   !> Leave absent when the value was already consumed and only partials are needed.
   real(wp), optional, intent(out) :: block(10,7,7)
   real(wp), optional, intent(out) :: dr(10,7,7,3),dqi(10,7,7),dqj(10,7,7)
   !> Undisplaced squared separation (bohr**2) for local curvature stencils.
   real(wp), optional, intent(in) :: screen_r2
   !> S only, from the same primitive pass as dr. Unlike D/Q, S is
   !! independent of the moment origin used by get_grad_multiint.
   real(wp), optional, intent(out) :: overlap(7,7)
   real(wp) :: cut,r2
   integer :: ni,nj,mi,mj,axis, np(2*maxcart), pc(2*maxcart)
   real(wp) :: ti(maxsph,maxcart),tj(maxsph,maxcart),alpha(2*nprim),coeff(2*nprim)
   real(wp) :: cart(10,maxcart,maxcart),g(3,19,maxcart,maxcart),a,b

   if (present(overlap)) overlap = 0.0_wp
   if (present(block)) block = 0.0_wp
   if (present(dr)) dr = 0.0_wp
   if (present(dqi)) dqi = 0.0_wp
   if (present(dqj)) dqj = 0.0_wp
   if (min(ci%l,cj%l)<0 .or. max(ci%l,cj%l)>3 .or. min(ci%nprim,cj%nprim)<1 &
      & .or. max(ci%nprim,cj%nprim)>nprim .or. .not.all(ieee_is_finite(vec))) then
      call env%error('Invalid shell pair or displacement', 'gxtb_shell_pair')
      return
   end if
   if (.not.valid_primitives(ci) .or. .not.valid_primitives(cj)) then
      call env%error('Invalid contracted Gaussian primitives', 'gxtb_shell_pair')
      return
   end if
   a = minval(ci%alpha(:ci%nprim))
   b = minval(cj%alpha(:cj%nprim))
   r2=dot_product(vec,vec)
   cut=gxtb_intcut
   ! Primitive exponents are fixed. Scaling only the screening threshold
   ! tests alpha*beta*r0**2 against cut*(alpha+beta) at every offset,
   ! while the integrals themselves still use the displaced vector.
   if (present(screen_r2)) then
      if (screen_r2>0._wp.and.r2/=screen_r2) cut=gxtb_intcut*r2/screen_r2
   end if
   if (a*b*r2>cut*(a+b)) return
   ni = (ci%l+1)*(ci%l+2)/2
   nj = (cj%l+1)*(cj%l+2)/2
   mi = 2*ci%l+1
   mj = 2*cj%l+1
   call harmonics(ci%l,ti)
   call harmonics(cj%l,tj)
   ! Each Cartesian component uses the same x^l-normalized contraction.
   np(:ni) = ci%nprim
   np(ni+1:) = cj%nprim
   pc(:ni) = 0
   pc(ni+1:) = nprim
   alpha = [ci%alpha,cj%alpha]
   coeff = [ci%coeff,cj%coeff]
   if (present(block)) call moments(block)
   if (present(dr).or.present(overlap)) then
      ! shiftintg in xtb_intgrad writes all 19 slots, even for s-s.
      call get_grad_multiint(0,ni,ni,nj,ci%l,cj%l,vec,origin,cut,np,pc,alpha,coeff,cart,g)
      if (present(overlap)) then
         ! Match project()'s sparse transform and summation order.
         block
            integer :: i,j,k
            real(wp) :: work(maxsph,maxcart)
            work=0.0_wp
            do i=1,mi
               do k=1,ni
                  if (ti(i,k)==0.0_wp) cycle
                  work(i,:nj)=work(i,:nj)+ti(i,k)*cart(1,:nj,k)
               end do
            end do
            do j=1,mj
               do k=1,nj
                  if (tj(j,k)==0.0_wp) cycle
                  overlap(:mi,j)=overlap(:mi,j)+tj(j,k)*work(:mi,k)
               end do
            end do
         end block
      end if
   end if
   if (present(dr)) then
      do axis=1,3
         cart(1,:nj,:ni) = g(axis,1,:nj,:ni)
         cart(2:10,:nj,:ni) = g(axis,11:19,:nj,:ni)
         call project(cart,ti(:mi,:ni),tj(:mj,:nj),dr(:,:,:,axis))
      end do
   end if
   if (present(dqi)) then
      coeff(:nprim) = ci%dc
      call moments(dqi)
      coeff(:nprim) = ci%coeff
   end if
   if (present(dqj)) then
      coeff(nprim+1:) = cj%dc
      call moments(dqj)
   end if
contains
   subroutine moments(out)
      real(wp), intent(out) :: out(10,7,7)
      real(wp) :: s(maxcart,maxcart), d(3,maxcart,maxcart), q(6,maxcart,maxcart)
      call get_multiints(0,ni,ni,nj,ci%l,cj%l,vec,origin,vec,cut,np,pc,alpha,coeff,s,d,q)
      cart(1,:nj,:ni) = s(:nj,:ni)
      cart(2:4,:nj,:ni) = d(:,:nj,:ni)
      cart(5:,:nj,:ni) = q(:,:nj,:ni)
      call project(cart,ti(:mi,:ni),tj(:mj,:nj),out)
   end subroutine moments
end subroutine gxtb_shell_pair

pure logical function valid_primitives(cg) result(valid)
   type(gxtb_cgto), intent(in) :: cg
   integer :: n
   n = cg%nprim
   valid = all(ieee_is_finite(cg%alpha(:n))) .and. all(ieee_is_finite(cg%coeff(:n))) &
      & .and. all(ieee_is_finite(cg%dc(:n)))
   if (valid) valid = all(cg%alpha(:n)>0.0_wp)
end function valid_primitives
end module xtb_gxtb_integrals
