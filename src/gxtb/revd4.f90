! SPDX-License-Identifier: LGPL-3.0-or-later
!> g-xTB 2.0.1 revD4, adapted from axtb 296b286 gxtb/src/revd4 and
!> d4/src/model.rs. Froitzheim et al., doi:10.26434/chemrxiv-2025-bjxvt.
module xtb_gxtb_revd4
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_constants, only : pi
   use xtb_gxtb_shared, only : d4_tanh,d4_refcn,d4_refcovcn,k3_pair
   use xtb_gxtb_v201, only : d4_refh,d4_refq,d4_rcov
   use xtb_gxtb_d4_data, only : refn,r4_over_r2,refsys,ascale,hcount,sscale,secaiw,alphaiw
   implicit none
   private
   public :: dispersion_terms, dispersion_kernel, dispersion_mixed
   real(wp), parameter :: freq(*)=[1.e-6_wp,0.05_wp,0.1_wp,0.2_wp,0.3_wp,0.4_wp,0.5_wp,0.6_wp, &
      & 0.7_wp,0.8_wp,0.9_wp,1.0_wp,1.2_wp,1.4_wp,1.6_wp,1.8_wp,2.0_wp,2.5_wp,3.0_wp,4.0_wp,5.0_wp,7.5_wp,10.0_wp]
contains
pure real(wp) function charge(z,q) result(val)
   integer, intent(in) :: z
   real(wp), intent(in) :: q
   integer :: k
   k=4*(z-1)
   val=d4_tanh(k+1)+d4_tanh(k+2)*tanh(q*d4_tanh(k+3)+d4_tanh(k+4))
end function

pure real(wp) function charge_second(z,q) result(val)
   integer, intent(in) :: z
   real(wp), intent(in) :: q
   integer :: k
   real(wp) :: t
   k=4*(z-1)
   t=tanh(q*d4_tanh(k+3)+d4_tanh(k+4))
   val=-2.0_wp*d4_tanh(k+2)*d4_tanh(k+3)**2*t*(1.0_wp-t*t)
end function

! The Gaussian multiplicity uses rounded reference CN, but distances in
! the weight exponent use reference covalent CN. Do not interchange them.
pure subroutine spectrum(z,other,cn,pol,dpol)
   real(wp), intent(out) :: pol(23),dpol(23)
   integer, intent(in) :: z,other
   real(wp), intent(in) :: cn
   real(wp) :: w(7),dw(7),wf,d,norm,sec,alpha(23),x
   integer :: k,n,r,g,bins(0:19),idx(7),mult,s
   k=7*(z-1)
   n=refn(z)
   wf=k3_pair(103*(other-1)+z)
   bins=0
   bins(0)=1
   do r=1,n
      idx(r)=max(0,min(19,nint(d4_refcn(k+r))))
      bins(idx(r))=bins(idx(r))+1
   end do
   w=0.0_wp
   dw=0.0_wp
   do r=1,n
      mult=bins(idx(r))
      d=cn-d4_refcovcn(k+r)
      do g=1,mult*(mult+1)/2
         x=exp(-g*wf*d*d)
         w(r)=w(r)+x
         dw(r)=dw(r)-2*g*wf*d*x
      end do
   end do
   norm=sum(w)
   if (norm<=1.0_wp/huge(norm)) then
      d=maxval(d4_refcovcn(k+1:k+n))
      w(:n)=merge(1.0_wp,0.0_wp,abs(d4_refcovcn(k+1:k+n)-d)<1.e-12_wp)
   else
      w=w/norm
      dw=(dw-w*sum(dw))/norm
   end if
   if (norm<=1.0_wp/huge(norm)) dw=0.0_wp
   pol=0.0_wp
   dpol=0.0_wp
   do r=1,n
      s=refsys(r,z)
      if (s==0) cycle
      sec=charge(s,d4_refh(k+r))/charge(s,0.0_wp)
      alpha=ascale(r,z)*(alphaiw(:,r,z)-hcount(r,z)*sscale(s)*secaiw(:,s)*sec)
      pol=pol+max(alpha,0.0_wp)*(w(r)/charge(z,d4_refq(k+r)))
      dpol=dpol+max(alpha,0.0_wp)*(dw(r)/charge(z,d4_refq(k+r)))
   end do
end subroutine

pure real(wp) function quad(prod)
   real(wp), intent(in) :: prod(23)
   quad=1.5_wp/pi*sum((prod(2:)+prod(:22))*(freq(2:)-freq(:22)))
end function

!> Two-body energy and neutral three-body ATM energy in Eh, and the
!> two-body potential dE/dq in Eh/e. Inputs: prepared geometry in bohr
!> and atomic Mulliken charges, not the P3 EEQ-BC guess.
!> Optional gradient at fixed Mulliken charges includes the independent
!> revD4 coordination response and all three ATM distances (Eh/bohr).
subroutine dispersion_terms(z,xyz,q,e,potential,grad)
   real(wp), optional, intent(out) :: grad(:,:)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),q(:)
   real(wp), intent(out) :: e(2),potential(:)
   real(wp), allocatable :: r2(:,:),pair(:,:),cn(:),r4(:),val(:),dv(:),neutral(:)
   real(wp) :: r,rc,x,rho,re,kij,prod(23),a,b,c,ang,six
   integer :: i,j,k,n
   real(wp), allocatable :: dr(:,:),dc(:,:),ratio(:,:),wc(:,:),weight(:)
   real(wp) :: si(23),sj(23),di(23),dj(23),dre,v(3),w,fac,abc(3),dangle(3),arg,der
   n=size(z)
   if (present(grad)) then
      allocate(dr(n,n),dc(n,n),ratio(n,n),wc(n,n),weight(n))
      grad=0.0_wp
      dr=0.0_wp; dc=0.0_wp; ratio=0.0_wp; wc=0.0_wp; weight=0.0_wp
   end if
   allocate(r2(n,n),pair(n,n),cn(n),r4(n),val(n),dv(n),neutral(n))
   cn=0.0_wp
   pair=0.0_wp
   e=0.0_wp
   potential=0.0_wp
   do i=1,n
      val(i)=charge(z(i),q(i))
      neutral(i)=charge(z(i),0.0_wp)
      k=4*(z(i)-1)
      x=tanh(q(i)*d4_tanh(k+3)+d4_tanh(k+4))
      dv(i)=d4_tanh(k+2)*d4_tanh(k+3)*(1-x*x)
      r4(i)=sqrt(0.5_wp*r4_over_r2(z(i))*sqrt(real(z(i),wp)))
      do j=1,i-1
         r2(i,j)=sum((xyz(:,i)-xyz(:,j))**2)
         if (r2(i,j)>30.0_wp**2.or.r2(i,j)<1.e-12_wp) cycle
         rc=d4_rcov(z(i))+d4_rcov(z(j))
         x=0.5_wp*(1+erf(-7.5_wp*(sqrt(r2(i,j))-rc)/rc))
         cn([i,j])=cn([i,j])+x
      end do
   end do
   do i=1,n
      do j=1,i-1
         if (r2(i,j)>50.0_wp**2) cycle
         r=sqrt(r2(i,j))
         rho=sqrt(3*r4(i)*r4(j))
         re=0.5_wp*8.5302496868_wp*(1+erf(-0.5395219242_wp*(r-0.654_wp*rho)))
         ! Linearity permits weighting the two atomic spectra before quadrature.
         call spectrum(z(i),z(j),cn(i),si,di)
         call spectrum(z(j),z(i),cn(j),sj,dj)
         prod=si*sj
         kij=quad(prod)
         six=kij/(r+re)**6
         if (r2(i,j)>=1.e-12_wp) then
            e(1)=e(1)-val(i)*val(j)*six
            potential(i)=potential(i)-dv(i)*val(j)*six
            potential(j)=potential(j)-dv(j)*val(i)*six
         end if
         if (present(grad)) then
            arg=0.5395219242_wp*(r-0.654_wp*rho)
            dre=-8.5302496868_wp*0.5395219242_wp*exp(-arg*arg)/sqrt(pi)
            ratio(i,j)=-6*(1+dre)/(r+re)
            dc(i,j)=quad(di*sj)/(r+re)**6
            dc(j,i)=quad(si*dj)/(r+re)**6
            if (r2(i,j)>=1.e-12_wp) then
               dr(i,j)=-val(i)*val(j)*six*ratio(i,j)
               weight(i)=weight(i)-val(i)*val(j)*dc(i,j)
               weight(j)=weight(j)-val(i)*val(j)*dc(j,i)
            end if
            if (six/=0.0_wp) then
               wc(i,j)=dc(i,j)/six
               wc(j,i)=dc(j,i)/six
            end if
         end if
         if (r>25.0_wp) cycle
         pair(i,j)=sqrt(abs(neutral(i)*neutral(j)*six))
         do k=1,j-1
            if (pair(i,k)==0.0_wp.or.pair(j,k)==0.0_wp) cycle
            a=r2(i,j); b=r2(i,k); c=r2(j,k)
            ang=1.0_wp+0.375_wp*(a+b-c)*(a+c-b)*(b+c-a)/(a*b*c)
            fac=1.826410691_wp*pair(i,j)*pair(i,k)*pair(j,k)
            e(2)=e(2)+fac*ang
            if (present(grad)) then
               abc=[a+b-c,a+c-b,b+c-a]
               dangle=0.375_wp/(a*b*c)*[abc(2)*abc(3)+abc(1)*(abc(3)-abc(2)), &
                  & abc(2)*abc(3)+abc(1)*(abc(2)-abc(3)),abc(1)*(abc(2)+abc(3))-abc(2)*abc(3)] &
                  & -(ang-1)/[a,b,c]
               w=fac*ang/2
               dr(i,j)=dr(i,j)+2*fac*sqrt(a)*dangle(1)+w*ratio(i,j)
               dr(i,k)=dr(i,k)+2*fac*sqrt(b)*dangle(2)+w*ratio(i,k)
               dr(j,k)=dr(j,k)+2*fac*sqrt(c)*dangle(3)+w*ratio(j,k)
               weight(i)=weight(i)+w*(wc(i,j)+wc(i,k))
               weight(j)=weight(j)+w*(wc(j,i)+wc(j,k))
               weight(k)=weight(k)+w*(wc(k,i)+wc(k,j))
            end if
         end do
      end do
   end do
   if (present(grad)) then
      do i=1,n
         do j=1,i-1
            r=sqrt(r2(i,j))
            der=dr(i,j)
            if (r<=30.0_wp.and.r>=1.e-6_wp) then
               rc=d4_rcov(z(i))+d4_rcov(z(j))
               der=der-(weight(i)+weight(j))*7.5_wp*exp(-(7.5_wp*(r-rc)/rc)**2)/(rc*sqrt(pi))
            end if
            v=der*(xyz(:,i)-xyz(:,j))/r
            grad(:,i)=grad(:,i)+v
            grad(:,j)=grad(:,j)-v
         end do
      end do
   end if
end subroutine

!> Directional derivative of the atomic charge potential dE/dq in Eh/e.
!> dq is in e per perturbation unit. For a geometry tangent also supply
!> dx (bohr per unit); include the independent revD4 CN and radial response.
!> Optional potential is the unperturbed two-body potential. ATM uses
!> neutral charges and contributes neither to this potential nor its tangent.
subroutine dispersion_kernel(z,xyz,q,dq,dpot,dx,potential)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),q(:),dq(:)
   real(wp), intent(out) :: dpot(:)
   real(wp), optional, intent(in) :: dx(:,:)
   real(wp), optional, intent(out) :: potential(:)
   real(wp), allocatable :: r2(:,:),cn(:),r4(:),val(:),dv(:),d2v(:),dcn(:)
   real(wp) :: dr,dre,dsix,arg
   real(wp) :: rc,x,r,rho,re,kij,prod(23),six
   real(wp) :: si(23),sj(23),di(23),dj(23)
   integer :: i,j,k,n
   n=size(z)
   allocate(r2(n,n),cn(n),r4(n),val(n),dv(n),d2v(n))
   r2=0.0_wp
   cn=0.0_wp
   dpot=0.0_wp
   if (present(potential)) potential=0.0_wp
   if (present(dx)) allocate(dcn(n),source=0.0_wp)
   do i=1,n
      val(i)=charge(z(i),q(i))
      k=4*(z(i)-1)
      x=tanh(q(i)*d4_tanh(k+3)+d4_tanh(k+4))
      dv(i)=d4_tanh(k+2)*d4_tanh(k+3)*(1.0_wp-x*x)
      d2v(i)=charge_second(z(i),q(i))
      r4(i)=sqrt(0.5_wp*r4_over_r2(z(i))*sqrt(real(z(i),wp)))
      do j=1,i-1
         r2(i,j)=sum((xyz(:,i)-xyz(:,j))**2)
         if (r2(i,j)>30.0_wp**2.or.r2(i,j)<1.e-12_wp) cycle
         rc=d4_rcov(z(i))+d4_rcov(z(j))
         x=0.5_wp*(1+erf(-7.5_wp*(sqrt(r2(i,j))-rc)/rc))
         cn([i,j])=cn([i,j])+x
         if (present(dx)) then
            r=sqrt(r2(i,j))
            dr=dot_product(xyz(:,i)-xyz(:,j),dx(:,i)-dx(:,j))/r
            dcn([i,j])=dcn([i,j])-dr*7.5_wp*exp(-(7.5_wp*(r-rc)/rc)**2)/(rc*sqrt(pi))
         end if
      end do
   end do
   do i=1,n
      do j=1,i-1
         if (r2(i,j)>50.0_wp**2.or.r2(i,j)<1.e-12_wp) cycle
         r=sqrt(r2(i,j))
         rho=sqrt(3*r4(i)*r4(j))
         re=0.5_wp*8.5302496868_wp*(1+erf(-0.5395219242_wp*(r-0.654_wp*rho)))
         call spectrum(z(i),z(j),cn(i),si,di)
         call spectrum(z(j),z(i),cn(j),sj,dj)
         prod=si*sj
         kij=quad(prod)
         six=kij/(r+re)**6
         dpot(i)=dpot(i)-six*(d2v(i)*val(j)*dq(i)+dv(i)*dv(j)*dq(j))
         dpot(j)=dpot(j)-six*(d2v(j)*val(i)*dq(j)+dv(j)*dv(i)*dq(i))
         if (present(potential)) then
            potential(i)=potential(i)-six*dv(i)*val(j)
            potential(j)=potential(j)-six*dv(j)*val(i)
         end if
         if (present(dx)) then
            dr=dot_product(xyz(:,i)-xyz(:,j),dx(:,i)-dx(:,j))/r
            arg=0.5395219242_wp*(r-0.654_wp*rho)
            dre=-8.5302496868_wp*0.5395219242_wp*exp(-arg*arg)/sqrt(pi)
            dsix=quad(di*sj*dcn(i)+si*dj*dcn(j))/(r+re)**6-6*six*(1+dre)*dr/(r+re)
            dpot(i)=dpot(i)-dsix*dv(i)*val(j)
            dpot(j)=dpot(j)-dsix*dv(j)*val(i)
         end if
      end do
   end do
end subroutine

!> Mixed second directional derivative of the total revD4 energy in Eh.
!> Geometry tangents dx and dy are in bohr per unit; qx, qy and qxy
!> are charge first and mixed derivatives in e per unit. The fixed-charge
!> geometry Hessian is evaluated by a local four-point derivative of the
!> explicit dispersion gradient; charge/geometry cross terms are analytic.
subroutine dispersion_mixed(z,xyz,q,dx,dy,qx,qy,qxy,e)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),q(:),dx(:,:),dy(:,:),qx(:),qy(:),qxy(:)
   real(wp), intent(out) :: e
   real(wp) :: step
   real(wp), allocatable :: gp(:,:),gm(:,:),g2p(:,:),g2m(:,:),pot(:),dpx(:),dpy(:),dpq(:)
   real(wp), allocatable :: work(:)
   real(wp) :: energies(2),fd
   integer :: n

   n=size(z)
   allocate(gp(3,n),gm(3,n),g2p(3,n),g2m(3,n),pot(n),dpx(n),dpy(n),dpq(n),work(n))

   step=2.e-4_wp/max(1._wp,maxval(abs(dx)))
   ! Fourth-order centered derivative of the fixed-charge explicit gradient
   ! along dx, contracted with dy. ATM is included in these gradient calls.
   call dispersion_terms(z,xyz+2.0_wp*step*dx,q,energies,work,g2p)
   call dispersion_terms(z,xyz+step*dx,q,energies,work,gp)
   call dispersion_terms(z,xyz-step*dx,q,energies,work,gm)
   call dispersion_terms(z,xyz-2.0_wp*step*dx,q,energies,work,g2m)
   fd=sum(dy*( -g2p+8.0_wp*gp-8.0_wp*gm+g2m ))/(12.0_wp*step)

   ! E_q is the supplied potential. Its directional derivatives provide
   ! E_xq, E_yq and E_qq without displaced SCF or global-gradient state.
   work=0.0_wp
   call dispersion_kernel(z,xyz,q,work,dpx,dx=dx,potential=pot)
   call dispersion_kernel(z,xyz,q,work,dpy,dx=dy)
   call dispersion_kernel(z,xyz,q,qy,dpq)
   e=fd+dot_product(qy,dpx)+dot_product(qx,dpy)+dot_product(qx,dpq)+dot_product(pot,qxy)
end subroutine
end module xtb_gxtb_revd4
