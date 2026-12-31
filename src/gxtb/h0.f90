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
   public :: one_electron,one_electron_tangent,h0_response,h0_mixed,h0_stencil_cache
   integer, parameter :: h0_stencil_cache_limit = 8*1024*1024
   !> Four local nodes of the H0 overlap and its five partial derivatives.
   type :: h0_stencil_cache
      private
      integer, allocatable :: z(:)
      real(wp), allocatable :: xyz(:,:),q(:),bcn(:),dy(:,:),qy(:),by(:)
      real(wp), allocatable :: values(:,:,:,:)
      logical, allocatable :: pair_valid(:,:,:)
      logical :: valid=.false.
   end type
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
   type(gxtb_moments), optional, intent(in) :: ints
   real(wp), allocatable, intent(out) :: h(:,:,:)
   type(gxtb_cgto) :: proj
   real(wp) :: block(10,7,7),aniso(3,b%nat),se(b%nsh),v(3),r,k(3),x,pa,pb,ks,alpha
   real(wp), allocatable :: sp(:,:),bar(:,:),dsp(:,:,:)
   real(wp) :: dr(10,7,7,3),di(10,7,7),dj(10,7,7),ds(b%nsh),dv(3),dx,dd(3),fac,rad,g(3),adj(7,7)
   integer :: axis
   integer :: a,c,i,j,l,m,u,w,ni,nj,t,np
   logical :: failed
   if (size(z)/=b%nat.or.any(z<1).or.any(z>size(acp_n)).or.any(shape(xyz)/=[3,b%nat]) &
      & .or.size(cn)/=b%nat) then
      call env%error('Invalid H0 geometry','one_electron')
      return
   end if
   allocate(h(b%nao,b%nao,3),sp(b%nao,7))
   h=0.0_wp
   aniso=0.0_wp
   if (present(ints)) then
      if (.not.allocated(ints%dipole)) then
         call env%error('Missing H0 moment integrals','one_electron')
         return
      end if
   end if
   if (present(response)) then
      if (.not.present(p).or..not.present(dip).or..not.present(ints)) then
         call env%error('Missing H0 gradient inputs','one_electron')
         return
      end if
      allocate(response%grad(3,b%nat),response%wc(b%nat),response%ws(b%nat),response%wh(b%nat),bar(b%nao,7))
      ! Hold only one ACP projector's three Cartesian and one charge partials.
      allocate(dsp(b%nao,7,4))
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
                  call gxtb_shell_pair(env,b%h0(i),b%h0(j),-v,dr=dr,dqi=di,dqj=dj,overlap=block(1,:,:))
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
            u=b%first_ao(i); ni=2*b%scf(i)%l+1
            if (present(response)) then
               call gxtb_shell_pair(env,b%scf(i),proj,v,dr=dr,dqi=di,overlap=block(1,:,:))
               call env%check(failed)
               if (failed) return
               dsp(u:u+ni-1,:np,:3)=dr(1,:ni,:np,:)
               dsp(u:u+ni-1,:np,4)=di(1,:ni,:np)
            else
               call gxtb_shell_pair(env,b%scf(i),proj,v,block)
               call env%check(failed)
               if (failed) return
            end if
            sp(u:u+ni-1,:np)=block(1,:ni,:np)
         end do
         if (present(response)) then
            bar(:,:np)=2*acp_level(t,z(a))*matmul(p,sp(:,:np))
            do i=1,b%nsh
               c=b%shell_atom(i)
               v=xyz(:,c)-xyz(:,a)
               if (norm2(v)>b%cutoff) cycle
               u=b%first_ao(i); ni=2*b%scf(i)%l+1
               response%ws(c)=response%ws(c)+sum(bar(u:u+ni-1,:np)*dsp(u:u+ni-1,:np,4))
               if (a==c) cycle
               do axis=1,3
                  dv(axis)=sum(bar(u:u+ni-1,:np)*dsp(u:u+ni-1,:np,axis))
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
   if (present(ints)) then
      do u=1,b%nao
         a=b%shell_atom(b%ao_shell(u))
         do w=1,u
            c=b%shell_atom(b%ao_shell(w))
            h(u,w,2)=-0.5_wp*(dot_product(aniso(:,a),ints%dipole(u,w,:))+dot_product(aniso(:,c),ints%dipole(w,u,:)))
            h(w,u,:)=h(u,w,:)
         end do
      end do
   end if
end subroutine

!> Directional derivative of all three one-electron slots (Eh/bohr along dx).
!> dqs/dqh are effective-charge directions; dints contains the corresponding
!> SCF-basis moment direction, including its moving-origin contribution. The
!> local-block and low-rank ACP derivative organization follows axtb
!> 296b286, crates/gxtb/src/tangent.rs (Froitzheim et al., 2025).
subroutine one_electron_tangent(env,z,xyz,cn,b,ints,dx,dcn,dqs,dqh,dints,dh,include_dipole,screen_xyz)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),cn(:),dx(:,:),dcn(:),dqs(:),dqh(:)
   type(gxtb_basis), intent(in) :: b
   type(gxtb_moments), intent(in) :: ints,dints
   real(wp), intent(out) :: dh(:,:,:)
   logical, optional, intent(in) :: include_dipole
   real(wp), optional, intent(in) :: screen_xyz(3,b%nat)
   call one_electron_tangent_impl(env,z,xyz,cn,b,ints,dx,dcn,dqs,dqh,dints,dh, &
      & include_dipole=include_dipole,screen_xyz=screen_xyz)
end subroutine one_electron_tangent

subroutine one_electron_tangent_impl(env,z,xyz,cn,b,ints,dx,dcn,dqs,dqh,dints,dh,include_dipole,screen_xyz,cache,sample)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),cn(:),dx(:,:),dcn(:),dqs(:),dqh(:)
   type(gxtb_basis), intent(in) :: b
   type(gxtb_moments), intent(in) :: ints,dints
   real(wp), intent(out) :: dh(:,:,:)
   logical, optional, intent(in) :: include_dipole
   real(wp), optional, intent(in) :: screen_xyz(3,b%nat)
   type(h0_stencil_cache), optional, intent(inout) :: cache
   integer, optional, intent(in) :: sample
   real(wp) :: screen_r2
   type(gxtb_cgto) :: proj
   real(wp) :: block(10,7,7),dr(10,7,7,3),di(10,7,7),dj(10,7,7)
   real(wp) :: aniso(3,b%nat),daniso(3,b%nat),v(3),dv(3),r,drad,fac,dfac
   real(wp) :: k(3),pa,pb,dpa,dpb,ks,alpha,raw(7,7),draw(7,7),se(b%nsh),dse(b%nsh)
   real(wp) :: sp(b%nao,7),dsp(b%nao,7),weight
   integer :: a,c,i,j,l,m,u,w,ni,nj,t,np,axis
   logical :: failed, do_dipole
   do_dipole=.true.
   if (present(include_dipole)) do_dipole=include_dipole
   dh=0.0_wp
   if (size(z)/=b%nat.or.any(shape(xyz)/=[3,b%nat]).or.any(shape(dx)/=[3,b%nat]) &
      & .or.size(cn)/=b%nat.or.size(dcn)/=b%nat.or.size(dqs)/=b%nat.or.size(dqh)/=b%nat &
      & .or.any(shape(dh)/=[b%nao,b%nao,3]) &
      & .or.(do_dipole.and.(.not.allocated(ints%dipole).or..not.allocated(dints%dipole)))) then
      call env%error('Invalid one-electron tangent inputs','one_electron_tangent')
      return
   end if
   aniso=0.0_wp; daniso=0.0_wp
   ! H0 diagonal self energies, with CN and H0-basis charge effects represented
   ! by the tabulated self-energy response (the basis charge does not enter it).
   do i=1,b%nsh
      a=b%shell_atom(i); t=i-b%first_shell(a)+1
      se(i)=h0_selfenergy(t,z(a))-cn(a)*h0_selfenergy_cn(t,z(a))
      dse(i)=-dcn(a)*h0_selfenergy_cn(t,z(a))
      do u=b%first_ao(i),b%first_ao(i+1)-1
         dh(u,u,1)=dse(i)
      end do
   end do
   do a=1,b%nat
      do c=1,a-1
         v=xyz(:,c)-xyz(:,a); dv=dx(:,c)-dx(:,a); r=norm2(v)
         if (r<=sqrt(epsilon(r))) then
            call env%error('Coincident H0 centers','one_electron_tangent'); return
         end if
         drad=dot_product(v,dv)/r
         if (do_dipole) then
            fac=0.25_wp*(h0_dip_scale(z(a))+h0_dip_scale(z(c))) &
               & *(1+erf(1.5_wp*(pair_radius(z(a),z(c))-r)))
            dfac=-0.75_wp*(h0_dip_scale(z(a))+h0_dip_scale(z(c))) &
               & *exp(-(1.5_wp*(r-pair_radius(z(a),z(c))))**2)/sqrt(pi)*drad
            aniso(:,a)=aniso(:,a)+fac*v
            aniso(:,c)=aniso(:,c)-fac*v
            daniso(:,a)=daniso(:,a)+fac*dv+dfac*v
            daniso(:,c)=daniso(:,c)-fac*dv-dfac*v
         end if
         screen_r2=dot_product(v,v)
         if (present(screen_xyz)) screen_r2=sum((screen_xyz(:,c)-screen_xyz(:,a))**2)
         if (sqrt(screen_r2)>b%cutoff) cycle
         k=0.0_wp
         do t=1,3
            if (h0_diat_scale(t,z(a))==0.0_wp.or.h0_diat_scale(t,z(c))==0.0_wp) cycle
            k(t)=2.0_wp/(1.0_wp/h0_diat_scale(t,z(a))+1.0_wp/h0_diat_scale(t,z(c)))
         end do
         do i=b%first_shell(a),b%first_shell(a+1)-1
            l=b%h0(i)%l; u=b%first_ao(i); ni=2*l+1
            pa=1+(2+0.0804696812_wp*r)*r/(radius(z(a))+radius(z(c)))*h0_shpoly2(z(a))*pg_h0_shpoly2(l+1)
            dpa=(2+2*0.0804696812_wp*r)/(radius(z(a))+radius(z(c)))*h0_shpoly2(z(a))*pg_h0_shpoly2(l+1)*drad
            do j=b%first_shell(c),b%first_shell(c+1)-1
               m=b%h0(j)%l; w=b%first_ao(j); nj=2*m+1
               pb=1+(2+0.0804696812_wp*r)*r/(radius(z(a))+radius(z(c)))*h0_shpoly2(z(c))*pg_h0_shpoly2(m+1)
               dpb=(2+2*0.0804696812_wp*r)/(radius(z(a))+radius(z(c)))*h0_shpoly2(z(c))*pg_h0_shpoly2(m+1)*drad
               ks=0.5_wp*(pg_h0_kshell(l+1)+pg_h0_kshell(m+1)); if(l+m==5)ks=1.5_wp*ks
               if (present(cache).and.present(sample)) then
                  call h0_cached_shell_pair(env,b%h0(i),b%h0(j),-v,screen_r2,i,j,u,w,ni,nj, &
                     & sample,cache,block,dr,di,dj)
               else
                  call gxtb_shell_pair(env,b%h0(i),b%h0(j),-v,block,dr,di,dj,screen_r2)
               end if
               call env%check(failed); if(failed)return
               raw(:ni,:nj)=block(1,:ni,:nj)
               draw(:ni,:nj)=di(1,:ni,:nj)*dqh(a)+dj(1,:ni,:nj)*dqh(c)
               do axis=1,3
                  draw(:ni,:nj)=draw(:ni,:nj)-dr(1,:ni,:nj,axis)*dv(axis)
               end do
               ! Angular channel scaling depends on the direction of the bond.
               if(max(l,m)<=2) then
                  call bond_directional(l,m,v/r,dv/r-v*drad/r**2,k,raw(:ni,:nj),draw(:ni,:nj))
               end if
               dh(u:u+ni-1,w:w+nj-1,1)=0.5_wp*ks*((dse(i)+dse(j))*pa*pb*raw(:ni,:nj) &
                  & +(se(i)+se(j))*((dpa*pb+pa*dpb)*raw(:ni,:nj)+pa*pb*draw(:ni,:nj)))
            end do
         end do
      end do
   end do
   ! Dipole anisotropy: differentiate both its pair potential and the supplied
   ! SCF dipole matrices, which already include all integral-basis responses.
   if (do_dipole) then
      do u=1,b%nao
         a=b%shell_atom(b%ao_shell(u))
         do w=1,u
            c=b%shell_atom(b%ao_shell(w))
            dh(u,w,2)=-0.5_wp*(dot_product(daniso(:,a),ints%dipole(u,w,:)) &
               & +dot_product(aniso(:,a),dints%dipole(u,w,:)) &
               & +dot_product(daniso(:,c),ints%dipole(w,u,:)) &
               & +dot_product(aniso(:,c),dints%dipole(w,u,:)))
            dh(w,u,2)=dh(u,w,2)
         end do
      end do
   end if
   ! ACP low-rank projector response, including AO-center and SCF charge terms.
   do a=1,b%nat
      do t=1,acp_n(z(a))
         if(acp_level(t,z(a))==0.0_wp)cycle
         l=acp_l(t,z(a)); alpha=acp_exp(t,z(a)); proj=gxtb_cgto()
         proj%l=l; proj%nprim=1; proj%alpha(1)=alpha
         proj%coeff(1)=(2*alpha/pi)**0.75_wp
         do j=1,l
            proj%coeff(1)=proj%coeff(1)*sqrt(4*alpha/(2*j-1))
         end do
         np=2*l+1; sp=0.0_wp; dsp=0.0_wp
         do i=1,b%nsh
            c=b%shell_atom(i); v=xyz(:,c)-xyz(:,a); dv=dx(:,c)-dx(:,a)
            screen_r2=dot_product(v,v)
            if (present(screen_xyz)) screen_r2=sum((screen_xyz(:,c)-screen_xyz(:,a))**2)
            if(sqrt(screen_r2)>b%cutoff)cycle
            call gxtb_shell_pair(env,b%scf(i),proj,v,block,dr,di,dj,screen_r2)
            call env%check(failed); if(failed)return
            u=b%first_ao(i); ni=2*b%scf(i)%l+1
            dsp(u:u+ni-1,:np)=di(1,:ni,:np)*dqs(c)
            do axis=1,3
               dsp(u:u+ni-1,:np)=dsp(u:u+ni-1,:np)+dr(1,:ni,:np,axis)*dv(axis)
            end do
            sp(u:u+ni-1,:np)=block(1,:ni,:np)
         end do
         weight=acp_level(t,z(a))
         do u=1,b%nao
            do w=1,u
               dh(u,w,3)=dh(u,w,3)+weight*(dot_product(dsp(u,:np),sp(w,:np))+dot_product(sp(u,:np),dsp(w,:np)))
            end do
         end do
      end do
   end do
   do u=1,b%nao
      do w=1,u-1
         dh(w,u,:)=dh(u,w,:)
      end do
   end do
end subroutine one_electron_tangent_impl

! Directional derivative of angular bond scaling, in-place on the raw block.
pure subroutine bond_directional(l,m,n,dn,k,s,ds)
   integer,intent(in)::l,m
   real(wp),intent(in)::n(3),dn(3),k(3)
   real(wp),intent(inout)::s(:,:),ds(:,:)
   real(wp)::pa(2*l+1,2*l+1,3),pb(2*m+1,2*m+1,3),dpa(2*l+1,2*l+1,3),dpb(2*m+1,2*m+1,3)
   real(wp)::a(2*l+1,2*l+1),b(2*m+1,2*m+1),da(2*l+1,2*l+1),db(2*m+1,2*m+1),rs(size(s,1),size(s,2)),rd(size(ds,1),size(ds,2))
   integer::i
   rs=s; rd=ds; s=0.0_wp; ds=0.0_wp
   call projectors(l,n,pa,dn,dpa); call projectors(m,n,pb,dn,dpb)
   do i=1,min(l,m)+1
      a=pa(:,:,i); b=pb(:,:,i); da=dpa(:,:,i); db=dpb(:,:,i)
      s=s+k(i)*matmul(matmul(a,rs),b)
      ds=ds+k(i)*(matmul(matmul(da,rs),b)+matmul(matmul(a,rd),b)+matmul(matmul(a,rs),db))
   end do
end subroutine bond_directional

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

!> A changed column invalidates all nodes. Ordinary CN and density affect
!> the contraction but not these basis integrals. Limit payload to 8 MiB.
subroutine h0_prepare_stencil_cache(cache,z,xyz,q,bcn,dy,qy,by,nao,nsh)
   use, intrinsic :: iso_fortran_env, only : int64
   type(h0_stencil_cache), intent(inout) :: cache
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),q(:),bcn(:),dy(:,:),qy(:),by(:)
   integer, intent(in) :: nao,nsh
   integer :: stat
   integer(int64) :: nbytes
   logical :: same
   same=cache%valid
   if (same) then
      same=size(cache%z)==size(z).and.size(cache%xyz,2)==size(xyz,2)
      if (same) same=all(cache%z==z).and.all(cache%xyz==xyz).and.all(cache%q==q) &
         & .and.all(cache%bcn==bcn).and.all(cache%dy==dy).and.all(cache%qy==qy).and.all(cache%by==by)
   end if
   if (same) return
   cache=h0_stencil_cache()
   nbytes=24_int64*nao*nao*(storage_size(0.0_wp)/8)+4_int64*nsh*nsh*(storage_size(.false.)/8) &
      & +size(z,kind=int64)*(10*storage_size(0.0_wp)+storage_size(0))/8
   if (nbytes>h0_stencil_cache_limit) return
   allocate(cache%z(size(z)),cache%xyz(3,size(z)),cache%q(size(q)),cache%bcn(size(bcn)), &
      & cache%dy(3,size(z)),cache%qy(size(qy)),cache%by(size(by)), &
      & cache%values(nao,nao,6,4),cache%pair_valid(nsh,nsh,4),stat=stat)
   if (stat/=0) then
      cache=h0_stencil_cache()
      return
   end if
   cache%pair_valid=.false.
   cache%z=z; cache%xyz=xyz; cache%q=q; cache%bcn=bcn
   cache%dy=dy; cache%qy=qy; cache%by=by
   cache%valid=.true.
end subroutine h0_prepare_stencil_cache

subroutine h0_cached_shell_pair(env,si,sj,v,screen_r2,ishell,jshell,u,w,ni,nj, &
      & sample,cache,block,dr,di,dj)
   type(TEnvironment), intent(inout) :: env
   type(gxtb_cgto), intent(in) :: si,sj
   real(wp), intent(in) :: v(3),screen_r2
   integer, intent(in) :: ishell,jshell,u,w,ni,nj,sample
   type(h0_stencil_cache), intent(inout) :: cache
   real(wp), intent(out) :: block(10,7,7),dr(10,7,7,3),di(10,7,7),dj(10,7,7)
   logical :: failed
   if (.not.cache%valid) then
      call gxtb_shell_pair(env,si,sj,v,block,dr,di,dj,screen_r2)
      return
   end if
   if (cache%pair_valid(ishell,jshell,sample)) then
      block=0.0_wp; dr=0.0_wp; di=0.0_wp; dj=0.0_wp
      block(1,:ni,:nj)=cache%values(u:u+ni-1,w:w+nj-1,1,sample)
      dr(1,:ni,:nj,1)=cache%values(u:u+ni-1,w:w+nj-1,2,sample)
      dr(1,:ni,:nj,2)=cache%values(u:u+ni-1,w:w+nj-1,3,sample)
      dr(1,:ni,:nj,3)=cache%values(u:u+ni-1,w:w+nj-1,4,sample)
      di(1,:ni,:nj)=cache%values(u:u+ni-1,w:w+nj-1,5,sample)
      dj(1,:ni,:nj)=cache%values(u:u+ni-1,w:w+nj-1,6,sample)
      return
   end if
   call gxtb_shell_pair(env,si,sj,v,block,dr,di,dj,screen_r2)
   call env%check(failed); if (failed) return
   cache%values(u:u+ni-1,w:w+nj-1,1,sample)=block(1,:ni,:nj)
   cache%values(u:u+ni-1,w:w+nj-1,2,sample)=dr(1,:ni,:nj,1)
   cache%values(u:u+ni-1,w:w+nj-1,3,sample)=dr(1,:ni,:nj,2)
   cache%values(u:u+ni-1,w:w+nj-1,4,sample)=dr(1,:ni,:nj,3)
   cache%values(u:u+ni-1,w:w+nj-1,5,sample)=di(1,:ni,:nj)
   cache%values(u:u+ni-1,w:w+nj-1,6,sample)=dj(1,:ni,:nj)
   cache%pair_valid(ishell,jshell,sample)=.true.
end subroutine h0_cached_shell_pair

!> Mixed directional derivative of Tr(P H0) and Tr(P ACP) in Eh. The
!> density is fixed; four samples of the first tangent rebuild only the contracted basis
!> and one-electron matrices, never an SCF state or a displaced geometry model.
subroutine h0_mixed(env,z,xyz,q,bcn,cn,p,dx,dy,qx,qy,qxy,bx,by,bxy,cx,cy,cxy,e,cache)
   use xtb_gxtb_basis, only : build_gxtb_basis
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),q(:),bcn(:),cn(:),p(:,:),dx(:,:),dy(:,:)
   real(wp), intent(in) :: qx(:),qy(:),qxy(:),bx(:),by(:),bxy(:),cx(:),cy(:),cxy(:)
   real(wp), intent(out) :: e(2)
   type(h0_stencil_cache), optional, intent(inout) :: cache
   type(gxtb_basis) :: b
   type(gxtb_moments) :: no_moments
   real(wp), allocatable :: dh(:,:,:)
   real(wp) :: x(4,2),offset(4),weight(4),step,dxq(size(z)),dxb(size(z)),dxc(size(z))
   integer :: i
   logical :: failed
   e=0.0_wp
   if (size(z)==0.or.any(shape(xyz)/=[3,size(z)]).or.any(shape(dx)/=shape(xyz)) &
      & .or.any(shape(dy)/=shape(xyz)).or.size(q)/=size(z).or.size(bcn)/=size(z) &
      & .or.size(cn)/=size(z).or.size(p,1)==0.or.size(p,2)/=size(p,1) &
      & .or.any([size(qx),size(qy),size(qxy),size(bx),size(by),size(bxy),size(cx),size(cy),size(cxy)]/=size(z))) then
      call env%error('Invalid mixed H0 inputs','h0_mixed')
      return
   end if
   step=2.0e-4_wp/max(1.0_wp,maxval(abs(dy)))
   offset=[-2.0_wp,-1.0_wp,1.0_wp,2.0_wp]
   weight=[1.0_wp,-8.0_wp,8.0_wp,-1.0_wp]
   do i=1,4
      call build_gxtb_basis(env,z,q+offset(i)*step*qy,bcn+offset(i)*step*by,b)
      call env%check(failed)
      if (failed) return
      if (size(p,1)/=b%nao) then
         call env%error('Density does not match H0 basis','h0_mixed'); return
      end if
      if (i==1.and.present(cache)) call h0_prepare_stencil_cache(cache,z,xyz,q,bcn,dy,qy,by,b%nao,b%nsh)
      if (.not.allocated(dh)) allocate(dh(b%nao,b%nao,3))
      dxq=qx+offset(i)*step*qxy
      dxb=bx+offset(i)*step*bxy
      dxc=cx+offset(i)*step*cxy
      call one_electron_tangent_impl(env,z,xyz+offset(i)*step*dy,cn+offset(i)*step*cy,b, &
         & no_moments,dx,dxc,b%q_scf%dq*dxq+b%q_scf%dcn*dxb, &
         & b%q_h0%dq*dxq+b%q_h0%dcn*dxb,no_moments,dh,include_dipole=.false.,screen_xyz=xyz, &
         & cache=cache,sample=i)
      call env%check(failed)
      if (failed) return
      x(i,1)=sum(p*dh(:,:,1))
      x(i,2)=sum(p*dh(:,:,3))
   end do
   e=matmul(weight,x)/(12.0_wp*step)
end subroutine h0_mixed
end module xtb_gxtb_h0
