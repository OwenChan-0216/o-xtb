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
   implicit none
   private
   public :: gxtb_geometry, prepare_gxtb_geometry, geometry_gradient, geometry_tangent, solve_gxtb_charges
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

pure subroutine count_pair(a,b,r,c,dc)
   integer, intent(in) :: a,b
   real(wp), intent(in) :: r
   real(wp), intent(out) :: c(3),dc(3)
   real(wp) :: rc(3),k(3),t(3)
   c=0.0_wp
   dc=0.0_wp
   if (r>25.0_wp) return
   rc=[cn_rcov(a)+cn_rcov(b),rcov_basis_cn(a)+rcov_basis_cn(b),eeqbc_cov_radii(a)+eeqbc_cov_radii(b)]
   k=[2.068_wp/rc(1),3.75_wp/rc(2),2.0_wp/rc(3)**0.75_wp]
   t=k*(rc-r)
   c=0.5_wp*(1.0_wp+erf(t))
   dc=-k*exp(-t*t)/rootpi
end subroutine

pure subroutine capacitance(a,b,r,c,dc)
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
subroutine prepare_gxtb_geometry(env,z,xyz,charge,g)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge
   type(gxtb_geometry), intent(out) :: g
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
end module xtb_gxtb_geometry
