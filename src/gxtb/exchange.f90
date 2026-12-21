! SPDX-License-Identifier: LGPL-3.0-or-later
!> g-xTB 2.0.1 Mulliken exchange and bond-order correction. Adapted from
!> axtb 296b286 exchange.rs, Froitzheim et al., doi:10.26434/chemrxiv-2025-bjxvt.
module xtb_gxtb_exchange
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_blas, only : mctc_gemm
   use xtb_gxtb_basis, only : gxtb_basis
   use xtb_gxtb_electrostatics, only : pair_radius,spin_index
   use xtb_gxtb_v201, only : fock_shell_hubbard,hubbard,fock_avg_exp,pg_fock_offdiag, &
      & fock_cscale,fock_crad,onecx,pg_fock_kq
   implicit none
   private
   public :: exchange_terms
contains

!> Evaluate exchange and bond order in Eh, given Mulliken shell charges from
!> total density p. fp and fm are derivatives with respect to p and spin
!> difference m, respectively, with term index last. Coordinates in bohr.
!> Optional vsh is dE/dq_shell, ds holds dE/dS at fixed charges and
!> grad the exchange kernel derivatives in Eh/bohr.
subroutine exchange_terms(z,xyz,b,s,q,p,m,e,fp,fm,vsh,ds,grad)
   real(wp), optional, intent(out) :: vsh(:),ds(:,:),grad(:,:)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),s(:,:),q(:),p(:,:),m(:,:)
   type(gxtb_basis), intent(in) :: b
   real(wp), intent(out) :: e(2)
   real(wp), allocatable, intent(out) :: fp(:,:,:),fm(:,:,:)
   real(wp), allocatable :: gx(:,:),bo(:,:),lam(:,:),u(:),xi(:),dq(:),dg(:,:),db(:,:)
   real(wp) :: damp,den,num
   real(wp) :: eta,g,r,kap,rv,rc
   integer :: i,j,a,c,k,l,t,n
   n=b%nao
   allocate(gx(b%nsh,b%nsh),bo(b%nat,b%nat),lam(b%nsh,b%nsh),u(b%nsh),xi(b%nsh),dq(b%nsh))
   allocate(fp(n,n,2),fm(n,n,2))
   allocate(dg(b%nsh,b%nsh),db(b%nat,b%nat))
   dg=0.0_wp
   db=0.0_wp
   if (present(ds)) ds=0.0_wp
   if (present(grad)) grad=0.0_wp
   lam=0.0_wp
   bo=0.0_wp
   do i=1,b%nsh
      a=b%shell_atom(i)
      k=i-b%first_shell(a)+1
      l=b%scf(i)%l+1
      u(i)=fock_shell_hubbard(k,z(a))*hubbard(z(a))
      xi(i)=fock_avg_exp(k,z(a))
      do j=1,i
         c=b%shell_atom(j)
         t=b%scf(j)%l+1
         r=norm2(xyz(:,a)-xyz(:,c))
         kap=0.0_wp
         if (a==c) then
            lam(i,j)=0.15_wp*onecx(spin_index(l,t),z(a))
            lam(j,i)=lam(i,j)
         else
            rv=pair_radius(z(a),z(c))
            kap=-0.2960502355_wp+0.0349817377_wp*rv
            rc=sqrt(fock_crad(z(a))*fock_crad(z(c)))
            bo(a,c)=0.25_wp*(fock_cscale(z(a))+fock_cscale(z(c)))*(1+erf((rc-r)/rv))
            bo(c,a)=bo(a,c)
            if (present(grad)) then
               db(a,c)=-0.5_wp*(fock_cscale(z(a))+fock_cscale(z(c)))*exp(-((rc-r)/rv)**2)/(sqrt(acos(-1.0_wp))*rv)
               db(c,a)=db(a,c)
            end if
         end if
         g=max(xi(i),xi(j))
         eta=(u(i)*u(j))**(g/2)*(2/(u(i)+u(j)))**(g-1)
         g=merge(1.3826597204_wp,sqrt(pg_fock_offdiag(l)*pg_fock_offdiag(t)),i==j)
         gx(i,j)=-0.125_wp*(0.15_wp+0.85_wp*erf(0.2_wp*r))/(r+exp(-kap*r)/(eta*g))
         gx(j,i)=gx(i,j)
         if (present(grad).and.a/=c) then
            damp=exp(-kap*r)/(eta*g)
            den=r+damp
            num=0.34_wp*exp(-(0.2_wp*r)**2)/sqrt(acos(-1.0_wp))
            dg(i,j)=(-0.125_wp*num-gx(i,j)*(1-kap*damp))/den
            dg(j,i)=dg(i,j)
         end if
      end do
   end do
   ! Each channel is quadratic at fixed q: 2(E(Pa)+E(Pb)) = E(P)+E(M).
   e=0.0_wp
   dq=0.0_wp
   call channel(b,s,p,q,gx,bo,lam,e,dq,fp,xyz,dg,db,ds,grad)
   if (any(m/=0.0_wp)) then
      call channel(b,s,m,q,gx,bo,lam,e,dq,fm,xyz,dg,db,ds,grad)
   else
      fm=0.0_wp
   end if
   if (present(vsh)) vsh=dq
   if (present(ds)) ds=0.5_wp*(ds+transpose(ds))
   ! Both channels' charge derivatives feed only the total-density Fock.
   do i=1,n
      do j=1,n
         fp(i,j,1)=fp(i,j,1)-0.5_wp*s(i,j)*(dq(b%ao_shell(i))+dq(b%ao_shell(j)))
      end do
   end do
end subroutine

subroutine channel(b,s,p,q,gx,bo,lam,e,dq,f,xyz,dg,db,ds,grad)
   real(wp), intent(in) :: xyz(:,:),dg(:,:),db(:,:)
   real(wp), optional, intent(inout) :: ds(:,:),grad(:,:)
   real(wp) :: v(3)
   type(gxtb_basis), intent(in) :: b
   real(wp), intent(in) :: s(:,:),p(:,:),q(:),gx(:,:),bo(:,:),lam(:,:)
   real(wp), intent(inout) :: e(2),dq(:)
   real(wp), intent(out) :: f(:,:,:)
   real(wp), allocatable :: ps(:,:),sps(:,:),dps(:,:),dsps(:,:),tmp(:,:)
   real(wp) :: k1,k2,k3,kb,ki,kj,rr,dl,dr,t1,t2,t3,t4
   integer :: i,j,h,k,a,c,l,n
   n=b%nao
   allocate(ps(n,n),sps(n,n),dps(n,n),dsps(n,n),tmp(n,n))
   call mctc_gemm(p,s,ps)
   call mctc_gemm(s,ps,sps)
   f=0.0_wp
   dps=0.0_wp
   dsps=0.0_wp
   do j=1,n
      k=b%ao_shell(j)
      c=b%shell_atom(k)
      kj=pg_fock_kq(b%scf(k)%l+1)
      do i=1,n
         h=b%ao_shell(i)
         a=b%shell_atom(h)
         l=b%scf(h)%l
         ki=pg_fock_kq(l+1)
         t1=ps(i,j)*ps(j,i)
         t2=p(i,j)*sps(i,j)
         t3=ps(i,j)**2
         t4=p(i,i)*sps(j,j)+ps(i,i)*ps(j,j)
         if (present(grad).and.a/=c) then
            v=xyz(:,a)-xyz(:,c)
            dr=dg(h,k)*(t1+t2)+0.5_wp*db(a,c)*t1
            v=dr*v/norm2(v)
            grad(:,a)=grad(:,a)+v
            grad(:,c)=grad(:,c)-v
         end if
         kb=0.5_wp*bo(a,c)
         e(2)=e(2)+kb*t1
         f(i,j,2)=2*kb*ps(j,i)
         dl=-lam(h,k)/16
         k3=dl*(1-0.5_wp*(ki*q(h)+kj*q(k)))
         dr=0.0_wp
         if (h==k.and.l>0) dr=lam(h,k)/(8*(2*l+1))
         rr=dr*(1-ki*q(h))
         k1=gx(h,k)+rr
         k2=k1+k3
         e(1)=e(1)+k1*t1+k2*t2+k3*(t3+t4)
         dq(h)=dq(h)-ki*(dr*(t1+t2)+0.5_wp*dl*(t2+t3+t4))
         dq(k)=dq(k)-kj*0.5_wp*dl*(t2+t3+t4)
         ! Reverse the products P, PS and SPS independently before symmetrizing.
         f(i,j,1)=f(i,j,1)+k2*sps(i,j)
         f(i,i,1)=f(i,i,1)+k3*sps(j,j)
         dps(i,j)=dps(i,j)+2*(k1*ps(j,i)+k3*ps(i,j))
         dps(i,i)=dps(i,i)+2*k3*ps(j,j)
         dsps(i,j)=dsps(i,j)+k2*p(i,j)
         dsps(j,j)=dsps(j,j)+k3*p(i,i)
      end do
   end do
   call mctc_gemm(s,dsps,dps,beta=1.0_wp)
   if (present(ds)) then
      ! Y=P S, Z=S Y. The adjoint of Y already includes S^T bar(Z).
      call mctc_gemm(dsps,ps,ds,transb='T',beta=1.0_wp)
      tmp=dps+f(:,:,2)
      call mctc_gemm(p,tmp,ds,beta=1.0_wp)
   end if
   call mctc_gemm(dps,s,f(:,:,1),beta=1.0_wp)
   call mctc_gemm(f(:,:,2),s,tmp)
   f(:,:,2)=0.5_wp*(tmp+transpose(tmp))
   f(:,:,1)=0.5_wp*(f(:,:,1)+transpose(f(:,:,1)))
end subroutine
end module xtb_gxtb_exchange
