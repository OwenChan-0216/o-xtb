! SPDX-License-Identifier: LGPL-3.0-or-later
!> g-xTB 2.0.1 one-electron matrices. Adapted from axtb 296b286 h0.rs,
!> Froitzheim et al., doi:10.26434/chemrxiv-2025-bjxvt.
module xtb_gxtb_h0
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_constants, only : pi
   use mctc_io_convert, only : aatoau
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_basis, only : gxtb_basis,gxtb_cgto
   use xtb_gxtb_integrals, only : gxtb_shell_pair
   use xtb_gxtb_matrices, only : gxtb_moments
   use xtb_gxtb_electrostatics, only : pair_radius
   use xtb_gxtb_v201, only : d4_rcov,h0_selfenergy,h0_selfenergy_cn,h0_diat_scale,h0_shpoly2, &
      & pg_h0_shpoly2,pg_h0_kshell,h0_dip_scale,acp_n,acp_l,acp_exp,acp_level
   implicit none
   private
   public :: one_electron
contains
pure real(wp) function radius(z)
   integer, intent(in) :: z
   select case(z)
   case(1)
      radius=0.7615595574470001_wp
   case(9)
      radius=0.9448629745_wp
   case(10)
      radius=1.15273282889_wp
   case default
      radius=d4_rcov(z)*0.75_wp/aatoau*1.889725949_wp
   end select
end function

! Bond-axis projectors without a transverse frame. For normalized d forms
! Q, sigma=n.Q.n and pi is the transverse part of 2 Q.n / sqrt(3).
pure subroutine projectors(l,n,p)
   integer, intent(in) :: l
   real(wp), intent(in) :: n(3)
   real(wp), intent(out) :: p(:,:,:)
   real(wp) :: u(5),t(3,5),x,y,z
   real(wp), parameter :: a=sqrt(3.0_wp)/2
   integer :: i,j
   p=0.0_wp
   select case(l)
   case(0)
      p(1,1,1)=1.0_wp
      return
   case(1)
      u(:3)=n([2,3,1])
   case(2)
      x=n(1); y=n(2); z=n(3)
      t(:,1)=[a*y,a*x,0.0_wp]
      t(:,2)=[0.0_wp,a*z,a*y]
      t(:,3)=[-x/2,-y/2,z]
      t(:,4)=[a*z,0.0_wp,a*x]
      t(:,5)=[a*x,-a*y,0.0_wp]
      u=matmul(n,t)
   end select
   do i=1,2*l+1
      do j=1,2*l+1
         p(i,j,1)=u(i)*u(j)
         if (l==2) p(i,j,2)=(dot_product(t(:,i),t(:,j))-p(i,j,1))/a**2
         p(i,j,l+1)=merge(1.0_wp,0.0_wp,i==j)-sum(p(i,j,:l))
      end do
   end do
end subroutine

subroutine scale_bond(la,lb,n,k,s)
   integer, intent(in) :: la,lb
   real(wp), intent(in) :: n(3),k(3)
   real(wp), intent(inout) :: s(:,:)
   real(wp) :: pa(2*la+1,2*la+1,3),pb(2*lb+1,2*lb+1,3),out(2*la+1,2*lb+1)
   integer :: i
   if (max(la,lb)>2) return
   call projectors(la,n,pa)
   call projectors(lb,n,pb)
   out=0.0_wp
   do i=1,min(la,lb)+1
      out=out+k(i)*matmul(matmul(pa(:,:,i),s),pb(:,:,i))
   end do
   s=out
end subroutine

!> Return symmetric H0, dipole anisotropy and ACP matrices separately in Eh.
!> Input is the matching prepared P2/P3 geometry in bohr and main-model CN.
subroutine one_electron(env,z,xyz,cn,b,ints,h)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),cn(:)
   type(gxtb_basis), intent(in) :: b
   type(gxtb_moments), intent(in) :: ints
   real(wp), allocatable, intent(out) :: h(:,:,:)
   type(gxtb_cgto) :: proj
   real(wp) :: block(10,7,7),aniso(3,b%nat),se(b%nsh),v(3),r,k(3),x,pa,pb,ks,alpha
   real(wp), allocatable :: sp(:,:)
   integer :: a,c,i,j,l,m,u,w,ni,nj,t,np
   logical :: failed
   if (size(z)/=b%nat.or.any(z<1).or.any(z>size(acp_n)).or.any(shape(xyz)/=[3,b%nat]) &
      & .or.size(cn)/=b%nat.or..not.allocated(ints%dipole)) then
      call env%error('Invalid H0 geometry','one_electron')
      return
   end if
   allocate(h(b%nao,b%nao,3),sp(b%nao,7))
   h=0.0_wp
   aniso=0.0_wp
   do i=1,b%nsh
      a=b%shell_atom(i)
      t=i-b%first_shell(a)+1
      se(i)=h0_selfenergy(t,z(a))-cn(a)*h0_selfenergy_cn(t,z(a))
      do u=b%first_ao(i),b%first_ao(i+1)-1
         h(u,u,1)=se(i)
      end do
   end do
   do a=1,b%nat
      do c=1,a-1
         v=xyz(:,c)-xyz(:,a)
         r=norm2(v)
         if (r<=sqrt(epsilon(r))) then
            call env%error('Coincident H0 centers','one_electron')
            return
         end if
         x=0.25_wp*(h0_dip_scale(z(a))+h0_dip_scale(z(c)))*(1+erf(1.5_wp*(pair_radius(z(a),z(c))-r)))
         aniso(:,a)=aniso(:,a)+x*v
         aniso(:,c)=aniso(:,c)-x*v
         if (r>b%cutoff) cycle
         ! Unavailable angular channels have zero scale. The reference
         ! obtains zero through 1/Inf; avoid dividing by zero in checked builds.
         k=0.0_wp
         do t=1,3
            if (h0_diat_scale(t,z(a))==0.0_wp.or.h0_diat_scale(t,z(c))==0.0_wp) cycle
            k(t)=2.0_wp/(1.0_wp/h0_diat_scale(t,z(a))+1.0_wp/h0_diat_scale(t,z(c)))
         end do
         x=(2.0_wp+0.0804696812_wp*r)*r/(radius(z(a))+radius(z(c)))
         do i=b%first_shell(a),b%first_shell(a+1)-1
            l=b%h0(i)%l
            u=b%first_ao(i)
            ni=2*l+1
            pa=1+x*h0_shpoly2(z(a))*pg_h0_shpoly2(l+1)
            do j=b%first_shell(c),b%first_shell(c+1)-1
               m=b%h0(j)%l
               w=b%first_ao(j)
               nj=2*m+1
               pb=1+x*h0_shpoly2(z(c))*pg_h0_shpoly2(m+1)
               ks=0.5_wp*(pg_h0_kshell(l+1)+pg_h0_kshell(m+1))
               if (l+m==5) ks=ks*1.5_wp
               call gxtb_shell_pair(env,b%h0(i),b%h0(j),-v,block)
               call env%check(failed)
               if (failed) return
               call scale_bond(l,m,v/r,k,block(1,:ni,:nj))
               h(u:u+ni-1,w:w+nj-1,1)=0.5_wp*(se(i)+se(j))*ks*pa*pb*block(1,:ni,:nj)
            end do
         end do
      end do
      ! ACP projectors act on the SCF basis, including same-center overlaps.
      do t=1,acp_n(z(a))
         if (acp_level(t,z(a))==0.0_wp) cycle
         l=acp_l(t,z(a))
         alpha=acp_exp(t,z(a))
         proj=gxtb_cgto()
         proj%l=l
         proj%nprim=1
         proj%alpha(1)=alpha
         proj%coeff(1)=(2*alpha/pi)**0.75_wp
         do j=1,l
            proj%coeff(1)=proj%coeff(1)*sqrt(4*alpha/(2*j-1))
         end do
         np=2*l+1
         sp=0.0_wp
         do i=1,b%nsh
            v=xyz(:,b%shell_atom(i))-xyz(:,a)
            if (norm2(v)>b%cutoff) cycle
            call gxtb_shell_pair(env,b%scf(i),proj,v,block)
            call env%check(failed)
            if (failed) return
            sp(b%first_ao(i):b%first_ao(i+1)-1,:np)=block(1,:2*b%scf(i)%l+1,:np)
         end do
         do u=1,b%nao
            do w=1,u
               h(u,w,3)=h(u,w,3)+acp_level(t,z(a))*dot_product(sp(u,:np),sp(w,:np))
            end do
         end do
      end do
   end do
   do u=1,b%nao
      a=b%shell_atom(b%ao_shell(u))
      do w=1,u
         c=b%shell_atom(b%ao_shell(w))
         h(u,w,2)=-0.5_wp*(dot_product(aniso(:,a),ints%dipole(u,w,:))+dot_product(aniso(:,c),ints%dipole(w,u,:)))
         h(w,u,:)=h(u,w,:)
      end do
   end do
end subroutine
end module xtb_gxtb_h0
