! SPDX-License-Identifier: LGPL-3.0-or-later
!> g-xTB 2.0.1 geometry and charge response, atomic units. Adapted from
!> axtb 296b286 cn.rs, eeqbc.rs, repulsion.rs, coulomb.rs and terms.rs.
!> Froitzheim et al., doi:10.26434/chemrxiv-2025-bjxvt.
module xtb_gxtb_geometry
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_constants, only : pi
   use xtb_mctc_lapack, only : lapack_getrf, lapack_getrs
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_parameters, only : gxtb_max_z
   use xtb_gxtb_shared, only : pauling_en, rcov_basis_cn, vdw_rad_packed
   use xtb_gxtb_v201, only : cn_rcov, eeqbc_chi, eeqbc_eta, eeqbc_rad, eeqbc_kcnchi, &
      & eeqbc_kqchi, eeqbc_cap, eeqbc_cov_radii, eeqbc_avg_cn, eeqbc_rvdw_scale, &
      & increment, rep_alpha, rep_cn, ipea_cn, hubbard_cn, aes_dip_scale
   use xtb_gxtb_profile, only : profile_context,profile_scope,profile_start,profile_stop
   implicit none
   private
   public :: gxtb_geometry, prepare_gxtb_geometry, geometry_gradient, geometry_tangent, geometry_mixed, solve_gxtb_charges
   real(wp), parameter :: rootpi=sqrt(pi), self=sqrt(2.0_wp/pi)

   !> Fixed-geometry EEQ-BC solution. CNs are dimensionless, q and qloc in e,
   !> core in Eh. Columns of scale and dscale/dCN: repulsion alpha, IPEA,
   !> Hubbard and AES dipole (last three are dimensionless multipliers).
   type :: gxtb_geometry
      real(wp) :: core=0.0_wp
      real(wp), allocatable :: cn(:), basis_cn(:), bc_cn(:), qloc(:), q(:), scale(:,:), dscale(:,:)
      integer, private, allocatable :: z(:), piv(:)
      real(wp), private, allocatable :: xyz(:,:), lu(:,:), width(:), dw(:), x(:), h(:), cap(:,:)
   end type
contains

pure subroutine count_pair(a,b,r,c,dc,d2c)
   real(wp), optional, intent(out) :: d2c(3)
   integer, intent(in) :: a,b
   real(wp), intent(in) :: r
   real(wp), intent(out) :: c(3),dc(3)
   real(wp) :: rc(3),k(3),t(3)
   c=0.0_wp
   dc=0.0_wp
   if (present(d2c)) d2c=0._wp
   if (r>25.0_wp) return
   rc=[cn_rcov(a)+cn_rcov(b),rcov_basis_cn(a)+rcov_basis_cn(b),eeqbc_cov_radii(a)+eeqbc_cov_radii(b)]
   k=[2.068_wp/rc(1),3.75_wp/rc(2),2.0_wp/rc(3)**0.75_wp]
   t=k*(rc-r)
   c=0.5_wp*(1.0_wp+erf(t))
   dc=-k*exp(-t*t)/rootpi
   if (present(d2c)) d2c=2*k*t*dc
end subroutine

pure subroutine capacitance(a,b,r,c,dc,d2c)
   real(wp), optional, intent(out) :: d2c
   integer, intent(in) :: a,b
   real(wp), intent(in) :: r
   real(wp), intent(out) :: c,dc
   real(wp) :: rv,t,p
   integer :: hi
   hi=max(a,b)
   ! Program convention: the conversion in vdw_pair cancels in this scale.
   rv=vdw_rad_packed(hi*(hi-1)/2+min(a,b))*0.5_wp*(eeqbc_rvdw_scale(a)+eeqbc_rvdw_scale(b))
   t=-0.75_wp*(r-rv)/rv
   p=sqrt(eeqbc_cap(a)*eeqbc_cap(b))
   c=p*0.5_wp*(1.0_wp+erf(t))
   dc=-p*0.75_wp*exp(-t*t)/(rv*rootpi)
   if (present(d2c)) d2c=1.5_wp*t*dc/rv
end subroutine

!> Factor and solve the bordered EEQ-BC system (atomic units), retaining LU
!> for transpose solves. Reject singular and ill-conditioned systems even
!> when a particular right-hand side accidentally has a small residual.
subroutine solve_gxtb_charges(env,a,rhs,lu,piv,y)
   type(TEnvironment), intent(inout) :: env
   real(wp), intent(in) :: a(:,:),rhs(:)
   real(wp), allocatable, intent(out) :: lu(:,:),y(:)
   integer, allocatable, intent(out) :: piv(:)
   real(wp), allocatable :: inv(:,:),sol(:,:)
   real(wp) :: cond
   integer :: m,i,info
   m=size(rhs)
   if (m<2.or.any(shape(a)/=[m,m]).or..not.all(ieee_is_finite(a)).or..not.all(ieee_is_finite(rhs))) then
      call env%error('Invalid EEQ-BC system','solve_gxtb_charges')
      return
   end if
   allocate(piv(m),inv(m,m),sol(m,1))
   lu=a
   call lapack_getrf(m,m,lu,m,piv,info)
   if (info/=0) then
      call env%error('Singular EEQ-BC equations','solve_gxtb_charges')
      return
   end if
   inv=0.0_wp
   do i=1,m
      inv(i,i)=1.0_wp
   end do
   call lapack_getrs('N',m,m,lu,m,piv,inv,m,info)
   if (info/=0.or..not.all(ieee_is_finite(inv))) then
      call env%error('Invalid EEQ-BC inverse norm','solve_gxtb_charges')
      return
   end if
   cond=maxval(sum(abs(a),dim=1))*maxval(sum(abs(inv),dim=1))
   if (cond>1.e12_wp) then
      call env%error('Ill-conditioned EEQ-BC equations','solve_gxtb_charges')
      return
   end if
   sol(:,1)=rhs
   call lapack_getrs('N',m,1,lu,m,piv,sol,m,info)
   if (info/=0.or..not.all(ieee_is_finite(sol))) then
      call env%error('Invalid EEQ-BC solution','solve_gxtb_charges')
      return
   end if
   y=sol(:,1)
   if (maxval(abs(matmul(a,y)-rhs))>1.e-10_wp.or.abs(sum(y(:m-1))-rhs(m))>1.e-10_wp) &
      & call env%error('EEQ-BC residual exceeds tolerance','solve_gxtb_charges')
end subroutine

!> Build molecular CN, basis CN, EEQ-BC charges and CN scales from xyz in
!> bohr and total charge in e. No periodic images or fragment constraints.
subroutine prepare_gxtb_geometry(env,z,xyz,charge,g,profile)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge
   type(gxtb_geometry), intent(out) :: g
   type(profile_context), optional, target, intent(inout) :: profile
   type(profile_scope) :: scope
   real(wp), allocatable :: a(:,:),rhs(:),y(:)
   real(wp) :: c(3),dc(3),r,p,dp,den,f,der,sigma
   integer :: n,m,i,j,k
   logical :: failed
   n=size(z)
   m=n+1
   if (n<1.or.any(z<1).or.any(z>gxtb_max_z).or.any(shape(xyz)/=[3,n]) &
      & .or..not.all(ieee_is_finite(xyz)).or..not.ieee_is_finite(charge)) then
      call env%error('Invalid g-xTB geometry or charge','prepare_gxtb_geometry')
      return
   end if
   g%z=z
   g%xyz=xyz
   allocate(g%cn(n),g%basis_cn(n),g%bc_cn(n),g%qloc(n),g%cap(n,n),g%scale(n,4),g%dscale(n,4),a(m,m),rhs(m))
   call profile_start(profile,scope,'geometry.cn')
   g%cn=0.0_wp
   g%basis_cn=0.0_wp
   g%bc_cn=0.0_wp
   g%qloc=charge/n
   g%cap=0.0_wp
   g%core=sum(increment(z))
   do i=1,n
      do j=1,i-1
         r=norm2(xyz(:,i)-xyz(:,j))
         if (r<=sqrt(epsilon(r))) then
            call env%error('Coincident g-xTB centers','prepare_gxtb_geometry')
            return
         end if
         call count_pair(z(i),z(j),r,c,dc)
         den=(pauling_en(z(j))-pauling_en(z(i)))/3.98_wp
         g%cn([i,j])=g%cn([i,j])+c(1)
         g%basis_cn([i,j])=g%basis_cn([i,j])+c(2)
         g%bc_cn([i,j])=g%bc_cn([i,j])+c(3)
         g%qloc(i)=g%qloc(i)+den*c(3)
         g%qloc(j)=g%qloc(j)-den*c(3)
         ! Capacitance is not subject to the 25 bohr CN cutoff.
         call capacitance(z(i),z(j),r,p,dp)
         g%cap(i,j)=-p
         g%cap(j,i)=-p
         g%cap(i,i)=g%cap(i,i)+p
         g%cap(j,j)=g%cap(j,j)+p
      end do
   end do
   call profile_stop(scope)
   call profile_start(profile,scope,'geometry.eeq')
   g%dw=-0.3_wp*eeqbc_rad(z)/eeqbc_avg_cn(z)**0.75_wp
   g%width=eeqbc_rad(z)+g%dw*g%bc_cn
   if (any(abs(g%width)<1.e-12_wp)) then
      call env%error('Vanishing EEQ-BC width','prepare_gxtb_geometry')
      return
   end if
   g%h=eeqbc_eta(z)+self/g%width
   g%x=-eeqbc_chi(z)+eeqbc_kcnchi(z)*g%bc_cn+eeqbc_kqchi(z)*g%qloc
   rhs(:n)=matmul(g%cap,g%x)
   rhs(m)=charge
   a(m,:n)=1.0_wp
   a(:n,m)=1.0_wp
   a(m,m)=0.0_wp
   do i=1,n
      k=z(i)
      f=sqrt(g%cn(i)+1.e-12_wp)
      der=0.5_wp/f
      g%dscale(i,:)=[rep_alpha(k)*rep_cn(k),ipea_cn(k),hubbard_cn(k),aes_dip_scale(k)]
      g%scale(i,:)=[rep_alpha(k),1.0_wp,1.0_wp,1.0_wp]+g%dscale(i,:)*(f-1.e-6_wp)
      g%dscale(i,:)=g%dscale(i,:)*der
      a(i,i)=1.0_wp+g%h(i)*g%cap(i,i)
      do j=1,i-1
         r=norm2(xyz(:,i)-xyz(:,j))
         sigma=hypot(g%width(i),g%width(j))
         a(i,j)=g%cap(i,j)*erf(r/sigma)/r
         a(j,i)=a(i,j)
      end do
   end do
   call solve_gxtb_charges(env,a,rhs,g%lu,g%piv,y)
   call profile_stop(scope)
   call env%check(failed)
   if (.not.failed) g%q=y(:n)
end subroutine

!> Reverse derivative of wq.q + wc.cn + wb.basis_cn at fixed weights.
!> Weights in Eh per e or Eh, output in Eh/bohr. Fold scale terms into wc.
subroutine geometry_gradient(env,g,wq,wc,wb,grad)
   type(TEnvironment), intent(inout) :: env
   type(gxtb_geometry), intent(in) :: g
   real(wp), intent(in) :: wq(:),wc(:),wb(:)
   real(wp), intent(out) :: grad(:,:)
   real(wp), allocatable :: w(:,:),cw(:),bc(:),local(:)
   real(wp) :: v(3),r,c(3),dc(3),den,cap,dct,sigma,t,gamma,gauss,sym,dedr,ds
   integer :: n,m,i,j,info
   grad=0.0_wp
   if (.not.allocated(g%q)) then
      call env%error('Missing EEQ-BC solution','geometry_gradient')
      return
   end if
   n=size(g%q)
   m=n+1
   if (any([size(wq),size(wc),size(wb)]/=n).or.any(shape(grad)/=[3,n]) &
      & .or..not.all(ieee_is_finite(wq)).or..not.all(ieee_is_finite(wc)).or..not.all(ieee_is_finite(wb))) then
      call env%error('Invalid geometry response inputs','geometry_gradient')
      return
   end if
   allocate(w(m,1))
   w(:,1)=[wq,0.0_wp]
   call lapack_getrs('T',m,1,g%lu,m,g%piv,w,m,info)
   if (info/=0.or..not.all(ieee_is_finite(w))) then
      call env%error('EEQ-BC adjoint solve failed','geometry_gradient')
      return
   end if
   associate(z=>g%z,q=>g%q,u=>w(:n,1))
      cw=matmul(g%cap,u)
      bc=cw*eeqbc_kcnchi(z)
      local=cw*eeqbc_kqchi(z)
      do i=1,n
         bc(i)=bc(i)+u(i)*q(i)*g%cap(i,i)*self*g%dw(i)/g%width(i)**2
         do j=1,i-1
            v=g%xyz(:,i)-g%xyz(:,j)
            r=norm2(v)
            sigma=hypot(g%width(i),g%width(j))
            t=r/sigma
            gamma=erf(t)/r
            gauss=2.0_wp*exp(-t*t)/rootpi
            call capacitance(z(i),z(j),r,cap,dct)
            sym=u(i)*q(j)+u(j)*q(i)
            ds=-sym*cap*gauss/sigma**3
            bc(i)=bc(i)+ds*g%width(i)*g%dw(i)
            bc(j)=bc(j)+ds*g%width(j)*g%dw(j)
            dedr=dct*((u(i)-u(j))*(g%x(i)-g%x(j))+sym*gamma &
               & -u(i)*g%h(i)*q(i)-u(j)*g%h(j)*q(j))+sym*cap*(gauss/sigma-gamma)/r
            grad(:,i)=grad(:,i)+dedr*v/r
            grad(:,j)=grad(:,j)-dedr*v/r
         end do
      end do
      ! Width derivatives from all neighbours must be complete before this pass.
      do i=1,n
         do j=1,i-1
            v=g%xyz(:,i)-g%xyz(:,j)
            r=norm2(v)
            call count_pair(z(i),z(j),r,c,dc)
            den=(pauling_en(z(j))-pauling_en(z(i)))/3.98_wp
            dedr=dc(1)*(wc(i)+wc(j))+dc(2)*(wb(i)+wb(j)) &
               & +dc(3)*(bc(i)+bc(j)+den*(local(i)-local(j)))
            grad(:,i)=grad(:,i)+dedr*v/r
            grad(:,j)=grad(:,j)-dedr*v/r
         end do
      end do
   end associate
end subroutine

!> Exact forward derivative of the prepared CN and EEQ-BC geometry response.
!> dx is a Cartesian direction in bohr; outputs are directional derivatives
!> of the main CN, basis CN and EEQ charges (dimensionless / e).
subroutine geometry_tangent(env,g,dx,dcn,dbcn,dq)
   type(TEnvironment), intent(inout) :: env
   type(gxtb_geometry), intent(in) :: g
   real(wp), intent(in) :: dx(:,:)
   real(wp), intent(out) :: dcn(:),dbcn(:),dq(:)
   real(wp), allocatable :: da(:,:),dcap(:,:),rhs(:),sol(:,:)
   real(wp), allocatable :: dqloc(:),dw(:),dxx(:),dbc(:)
   real(wp) :: v(3),r,dr,c(3),dc(3),den,p,dp,dsigma,sigma,t,gauss,kern,dkern
   integer :: n,m,i,j,info

   dcn=0.0_wp
   dbcn=0.0_wp
   dq=0.0_wp
   if (.not.allocated(g%q)) then
      call env%error('Missing EEQ-BC solution','geometry_tangent')
      return
   end if
   n=size(g%q)
   m=n+1
   if (size(dcn)/=n.or.size(dbcn)/=n.or.size(dq)/=n.or.any(shape(dx)/=[3,n]) &
      & .or..not.all(ieee_is_finite(dx))) then
      call env%error('Invalid geometry tangent inputs','geometry_tangent')
      return
   end if
   allocate(da(n,n),dcap(n,n),rhs(m),sol(m,1),dqloc(n),dw(n),dxx(n),dbc(n))
   dbc=0.0_wp
   da=0.0_wp
   dcap=0.0_wp
   dqloc=0.0_wp
   do i=1,n
      do j=1,i-1
         v=g%xyz(:,i)-g%xyz(:,j)
         r=norm2(v)
         dr=dot_product(v/r,dx(:,i)-dx(:,j))
         call count_pair(g%z(i),g%z(j),r,c,dc)
         dcn(i)=dcn(i)+dc(1)*dr
         dcn(j)=dcn(j)+dc(1)*dr
         dbcn(i)=dbcn(i)+dc(2)*dr
         dbcn(j)=dbcn(j)+dc(2)*dr
         dbc([i,j])=dbc([i,j])+dc(3)*dr
         den=(pauling_en(g%z(j))-pauling_en(g%z(i)))/3.98_wp
         dqloc(i)=dqloc(i)+den*dc(3)*dr
         dqloc(j)=dqloc(j)-den*dc(3)*dr
         call capacitance(g%z(i),g%z(j),r,p,dp)
         dcap(i,i)=dcap(i,i)+dp*dr
         dcap(j,j)=dcap(j,j)+dp*dr
         dcap(i,j)=-dp*dr
         dcap(j,i)=dcap(i,j)
      end do
   end do
   ! The EEQ width and electronegativity use the third (BC) count,
   ! not the second count used in the contracted basis.
   dw=g%dw*dbc
   dxx=eeqbc_kcnchi(g%z)*dbc+eeqbc_kqchi(g%z)*dqloc
   do i=1,n
      da(i,i)=(-self/g%width(i)**2*dw(i))*g%cap(i,i)+g%h(i)*dcap(i,i)
      rhs(i)=sum(dcap(i,:)*g%x)+dot_product(g%cap(i,:),dxx)
      do j=1,n
         if (j==i) cycle
         v=g%xyz(:,i)-g%xyz(:,j)
         r=norm2(v)
         dr=dot_product(v/r,dx(:,i)-dx(:,j))
         sigma=hypot(g%width(i),g%width(j))
         dsigma=(g%width(i)*dw(i)+g%width(j)*dw(j))/sigma
         t=r/sigma
         gauss=2.0_wp*exp(-t*t)/rootpi
         kern=erf(t)/r
         dkern=(gauss/sigma-kern)*dr/r-gauss*dsigma/sigma**2
         da(i,j)=dcap(i,j)*kern+g%cap(i,j)*dkern
      end do
   end do
   do i=1,n
      rhs(i)=rhs(i)-dot_product(da(i,:n),g%q(:n))
   end do
   rhs(m)=0.0_wp
   sol(:,1)=rhs
   call lapack_getrs('N',m,1,g%lu,m,g%piv,sol,m,info)
   if (info/=0.or..not.all(ieee_is_finite(sol))) then
      call env%error('EEQ-BC tangent solve failed','geometry_tangent')
      return
   end if
   dq=sol(:n,1)
end subroutine geometry_tangent

!> Analytic mixed CN and EEQ-BC charge derivatives, per bohr squared
!> for Cartesian unit vectors. Last index 1,2,3 denotes x,y,xy.
subroutine geometry_mixed(env,g,dx,dy,cnxy,bcnxy,qxy)
   type(TEnvironment), intent(inout) :: env
   type(gxtb_geometry), intent(in) :: g
   real(wp), intent(in) :: dx(:,:),dy(:,:)
   real(wp), intent(out) :: cnxy(:),bcnxy(:),qxy(:)
   real(wp), allocatable :: cap(:,:,:),da(:,:,:),bc(:,:),ql(:,:),dw(:,:),dh(:,:),chi(:,:),rhs(:,:)
   real(wp) :: r,dr(3),c(3),dc(3),dcc(3),p,dp,dpp,dd(3),den,sig,ds(3),t,dt(3),a,daij(3),f,k,dk(3)
   integer :: i,j,n,l,info
   cnxy=0._wp; bcnxy=0._wp; qxy=0._wp
   n=size(qxy)
   if (.not.allocated(g%q).or.n<1.or.size(cnxy)/=n.or.size(bcnxy)/=n.or.any(shape(dx)/=[3,n]).or. &
      & any(shape(dy)/=[3,n]).or..not.all(ieee_is_finite(dx)).or..not.all(ieee_is_finite(dy))) then
      call env%error('Invalid mixed geometry inputs','geometry_mixed'); return
   end if
   if (size(g%q)/=n.or..not.allocated(g%lu)) then
      call env%error('Missing or mismatched EEQ solution','geometry_mixed'); return
   end if
   allocate(cap(n,n,3),da(n,n,3),bc(n,3),ql(n,3),dw(n,3),dh(n,3),chi(n,3),rhs(n+1,3))
   cap=0._wp; bc=0._wp; ql=0._wp; rhs=0._wp
   do i=1,n
      do j=1,i-1
         call distance(i,j,r,dr)
         call count_pair(g%z(i),g%z(j),r,c,dc,dcc)
         dd=dc*dr(3)+dcc*dr(1)*dr(2)
         cnxy([i,j])=cnxy([i,j])+dd(1)
         bcnxy([i,j])=bcnxy([i,j])+dd(2)
         dd=[dc(3)*dr(:2),dd(3)]
         bc(i,:)=bc(i,:)+dd; bc(j,:)=bc(j,:)+dd
         den=(pauling_en(g%z(j))-pauling_en(g%z(i)))/3.98_wp
         ql(i,:)=ql(i,:)+den*dd; ql(j,:)=ql(j,:)-den*dd
         call capacitance(g%z(i),g%z(j),r,p,dp,dpp)
         dd=dp*dr; dd(3)=dd(3)+dpp*dr(1)*dr(2)
         cap(i,i,:)=cap(i,i,:)+dd; cap(j,j,:)=cap(j,j,:)+dd
         cap(i,j,:)=-dd; cap(j,i,:)=-dd
      end do
   end do
   do l=1,3
      chi(:,l)=eeqbc_kcnchi(g%z)*bc(:,l)+eeqbc_kqchi(g%z)*ql(:,l)
      dw(:,l)=g%dw*bc(:,l)
      dh(:,l)=-self*dw(:,l)/g%width**2
   end do
   dh(:,3)=dh(:,3)+2*self*dw(:,1)*dw(:,2)/g%width**3
   do i=1,n
      da(i,i,:)=dh(i,:)*g%cap(i,i)+g%h(i)*cap(i,i,:)
      da(i,i,3)=da(i,i,3)+dh(i,1)*cap(i,i,2)+dh(i,2)*cap(i,i,1)
      do j=1,i-1
         call distance(i,j,r,dr)
         sig=hypot(g%width(i),g%width(j))
         ds=(g%width(i)*dw(i,:)+g%width(j)*dw(j,:))/sig
         ds(3)=ds(3)+(dw(i,1)*dw(i,2)+dw(j,1)*dw(j,2)-ds(1)*ds(2))/sig
         ! Differentiate sig*t=r and r*k=erf(t) implicitly.
         t=r/sig; dt=(dr-t*ds)/sig
         dt(3)=dt(3)-(ds(1)*dt(2)+ds(2)*dt(1))/sig
         f=2*exp(-t*t)/rootpi; k=erf(t)/r
         dk=(f*dt-k*dr)/r
         dk(3)=dk(3)-(2*t*f*dt(1)*dt(2)+dr(1)*dk(2)+dr(2)*dk(1))/r
         a=g%cap(i,j); daij=a*dk+k*cap(i,j,:)
         daij(3)=daij(3)+dk(1)*cap(i,j,2)+dk(2)*cap(i,j,1)
         da(i,j,:)=daij; da(j,i,:)=daij
      end do
   end do
   do l=1,3
      rhs(:n,l)=matmul(cap(:,:,l),g%x)+matmul(g%cap,chi(:,l))-matmul(da(:,:,l),g%q)
   end do
   ! The border is constant. Both first responses share one LU solve.
   call lapack_getrs('N',n+1,2,g%lu,n+1,g%piv,rhs,n+1,info)
   if (info/=0) then
      call env%error('EEQ first response failed','geometry_mixed'); return
   end if
   rhs(:n,3)=rhs(:n,3)+matmul(cap(:,:,1),chi(:,2))+matmul(cap(:,:,2),chi(:,1)) &
      & -matmul(da(:,:,1),rhs(:n,2))-matmul(da(:,:,2),rhs(:n,1))
   call lapack_getrs('N',n+1,1,g%lu,n+1,g%piv,rhs(:,3:3),n+1,info)
   if (info/=0.or..not.all(ieee_is_finite(rhs))) then
      call env%error('EEQ mixed response failed','geometry_mixed'); return
   end if
   qxy=rhs(:n,3)
contains
   subroutine distance(a,b,r,d)
      integer, intent(in) :: a,b
      real(wp), intent(out) :: r,d(3)
      real(wp) :: v(3),x(3),y(3)
      v=g%xyz(:,a)-g%xyz(:,b); x=dx(:,a)-dx(:,b); y=dy(:,a)-dy(:,b)
      r=norm2(v); d(1)=dot_product(v,x)/r; d(2)=dot_product(v,y)/r
      d(3)=(dot_product(x,y)-d(1)*d(2))/r
   end subroutine
end subroutine geometry_mixed
end module xtb_gxtb_geometry
