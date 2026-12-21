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
   public :: one_electron,h0_response
   !> Geometry derivatives of Tr(P H0), in Eh/bohr and Eh per CN or
   !> effective charge; aniso is the dipole potential in Eh/bohr.
   type :: h0_response
      real(wp), allocatable :: grad(:,:),wc(:),ws(:),wh(:),aniso(:,:)
   end type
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
pure subroutine dforms(n,t)
   real(wp), intent(in) :: n(3)
   real(wp), intent(out) :: t(3,5)
   real(wp), parameter :: a=sqrt(3.0_wp)/2
   associate(x=>n(1),y=>n(2),z=>n(3))
      t(:,1)=[a*y,a*x,0.0_wp]
      t(:,2)=[0.0_wp,a*z,a*y]
      t(:,3)=[-x/2,-y/2,z]
      t(:,4)=[a*z,0.0_wp,a*x]
      t(:,5)=[a*x,-a*y,0.0_wp]
   end associate
end subroutine

pure subroutine projectors(l,n,p,dn,dp)
   real(wp), optional, intent(in) :: dn(3)
   real(wp), optional, intent(out) :: dp(:,:,:)
   integer, intent(in) :: l
   real(wp), intent(in) :: n(3)
   real(wp), intent(out) :: p(:,:,:)
   real(wp) :: u(5),t(3,5),du(5),dt(3,5)
   real(wp), parameter :: a=sqrt(3.0_wp)/2
   integer :: i,j
   p=0.0_wp
   if (present(dp)) dp=0.0_wp
   select case(l)
   case(0)
      p(1,1,1)=1.0_wp
      return
   case(1)
      u(:3)=n([2,3,1])
      if (present(dn)) du(:3)=dn([2,3,1])
   case(2)
      call dforms(n,t)
      u=matmul(n,t)
      if (present(dn)) then
         call dforms(dn,dt)
         du=2*matmul(dn,t)
      end if
   end select
   do i=1,2*l+1
      do j=1,2*l+1
         p(i,j,1)=u(i)*u(j)
         if (l==2) p(i,j,2)=(dot_product(t(:,i),t(:,j))-p(i,j,1))/a**2
         p(i,j,l+1)=merge(1.0_wp,0.0_wp,i==j)-sum(p(i,j,:l))
         if (present(dp)) then
            dp(i,j,1)=du(i)*u(j)+u(i)*du(j)
            if (l==2) dp(i,j,2)=(dot_product(dt(:,i),t(:,j))+dot_product(t(:,i),dt(:,j))-dp(i,j,1))/a**2
            dp(i,j,l+1)=-sum(dp(i,j,:l))
         end if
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
!> With density and dipoles supplied, also differentiate H0 and the ACP.
subroutine one_electron(env,z,xyz,cn,b,ints,h,p,dip,response)
   real(wp), optional, intent(in) :: p(:,:),dip(:,:)
   type(h0_response), optional, intent(out) :: response
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),cn(:)
   type(gxtb_basis), intent(in) :: b
   type(gxtb_moments), intent(in) :: ints
   real(wp), allocatable, intent(out) :: h(:,:,:)
   type(gxtb_cgto) :: proj
   real(wp) :: block(10,7,7),aniso(3,b%nat),se(b%nsh),v(3),r,k(3),x,pa,pb,ks,alpha
   real(wp), allocatable :: sp(:,:),bar(:,:)
   real(wp) :: dr(10,7,7,3),di(10,7,7),dj(10,7,7),ds(b%nsh),dv(3),dx,dd(3),fac,rad,g(3),adj(7,7)
   integer :: axis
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
   if (present(response)) then
      if (.not.present(p).or..not.present(dip)) then
         call env%error('Missing H0 gradient inputs','one_electron')
         return
      end if
      allocate(response%grad(3,b%nat),response%wc(b%nat),response%ws(b%nat),response%wh(b%nat),bar(b%nao,7))
      response%grad=0.0_wp; response%wc=0.0_wp; response%ws=0.0_wp; response%wh=0.0_wp
   end if
   do i=1,b%nsh
      a=b%shell_atom(i)
      t=i-b%first_shell(a)+1
      se(i)=h0_selfenergy(t,z(a))-cn(a)*h0_selfenergy_cn(t,z(a))
      ds(i)=-h0_selfenergy_cn(t,z(a))
      do u=b%first_ao(i),b%first_ao(i+1)-1
         h(u,u,1)=se(i)
         if (present(response)) response%wc(a)=response%wc(a)+ds(i)*p(u,u)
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
         if (present(response)) then
            dd=dip(:,a)-dip(:,c)
            dx=-0.75_wp*(h0_dip_scale(z(a))+h0_dip_scale(z(c)))*exp(-(1.5_wp*(r-pair_radius(z(a),z(c))))**2)/sqrt(pi)
            dv=x*dd+dx*dot_product(dd,v)*v/r
            response%grad(:,a)=response%grad(:,a)-dv
            response%grad(:,c)=response%grad(:,c)+dv
         end if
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
               if (present(response)) then
                  call gxtb_shell_pair(env,b%h0(i),b%h0(j),-v,block,dr,di,dj)
               else
                  call gxtb_shell_pair(env,b%h0(i),b%h0(j),-v,block)
               end if
               call env%check(failed)
               if (failed) return
               if (present(response)) then
                  adj(:ni,:nj)=p(u:u+ni-1,w:w+nj-1)
                  call bond_gradient(l,m,v/r,k,block(1,:ni,:nj),adj(:ni,:nj),g)
                  ! Each interatomic block occurs twice in the density trace.
                  call scale_bond(l,m,v/r,k,adj(:ni,:nj))
                  fac=ks*sum(adj(:ni,:nj)*block(1,:ni,:nj))
                  response%wc(a)=response%wc(a)+ds(i)*fac*pa*pb
                  response%wc(c)=response%wc(c)+ds(j)*fac*pa*pb
                  dx=(2+2*0.0804696812_wp*r)/(radius(z(a))+radius(z(c)))
                  rad=dx*(h0_shpoly2(z(a))*pg_h0_shpoly2(l+1)*pb+h0_shpoly2(z(c))*pg_h0_shpoly2(m+1)*pa)
                  dv=(se(i)+se(j))*(fac*rad*v/r+ks*pa*pb*g/r)
                  adj(:ni,:nj)=adj(:ni,:nj)*ks*pa*pb*(se(i)+se(j))
                  do axis=1,3
                     dv(axis)=dv(axis)-sum(adj(:ni,:nj)*dr(1,:ni,:nj,axis))
                  end do
                  response%wh(a)=response%wh(a)+sum(adj(:ni,:nj)*di(1,:ni,:nj))
                  response%wh(c)=response%wh(c)+sum(adj(:ni,:nj)*dj(1,:ni,:nj))
                  response%grad(:,a)=response%grad(:,a)-dv
                  response%grad(:,c)=response%grad(:,c)+dv
               end if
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
         if (present(response)) then
            bar(:,:np)=2*acp_level(t,z(a))*matmul(p,sp(:,:np))
            do i=1,b%nsh
               c=b%shell_atom(i)
               v=xyz(:,c)-xyz(:,a)
               if (norm2(v)>b%cutoff) cycle
               call gxtb_shell_pair(env,b%scf(i),proj,v,block,dr,di)
               call env%check(failed)
               if (failed) return
               u=b%first_ao(i); ni=2*b%scf(i)%l+1
               response%ws(c)=response%ws(c)+sum(bar(u:u+ni-1,:np)*di(1,:ni,:np))
               if (a==c) cycle
               do axis=1,3
                  dv(axis)=sum(bar(u:u+ni-1,:np)*dr(1,:ni,:np,axis))
               end do
               response%grad(:,c)=response%grad(:,c)+dv
               response%grad(:,a)=response%grad(:,a)-dv
            end do
         end if
         do u=1,b%nao
            do w=1,u
               h(u,w,3)=h(u,w,3)+acp_level(t,z(a))*dot_product(sp(u,:np),sp(w,:np))
            end do
         end do
      end do
   end do
   if (present(response)) response%aniso=aniso
   do u=1,b%nao
      a=b%shell_atom(b%ao_shell(u))
      do w=1,u
         c=b%shell_atom(b%ao_shell(w))
         h(u,w,2)=-0.5_wp*(dot_product(aniso(:,a),ints%dipole(u,w,:))+dot_product(aniso(:,c),ints%dipole(w,u,:)))
         h(w,u,:)=h(u,w,:)
      end do
   end do
end subroutine

! Angular derivative of the bond scaling contracted with an AO block.
pure subroutine bond_gradient(l,m,n,k,s,p,g)
   integer, intent(in) :: l,m
   real(wp), intent(in) :: n(3),k(3),s(:,:),p(:,:)
   real(wp), intent(out) :: g(3)
   real(wp) :: a(2*l+1,2*l+1,3),b(2*m+1,2*m+1,3),da(2*l+1,2*l+1,3),db(2*m+1,2*m+1,3),dn(3)
   integer :: i,j
   g=0.0_wp
   if (max(l,m)>2) return
   do i=1,3
      dn=-n(i)*n
      dn(i)=dn(i)+1
      call projectors(l,n,a,dn,da)
      call projectors(m,n,b,dn,db)
      do j=1,min(l,m)+1
         g(i)=g(i)+k(j)*sum(p*(matmul(matmul(da(:,:,j),s),b(:,:,j))+matmul(matmul(a(:,:,j),s),db(:,:,j))))
      end do
   end do
end subroutine
end module xtb_gxtb_h0
