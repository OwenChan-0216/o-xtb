! SPDX-License-Identifier: LGPL-3.0-or-later
!> g-xTB 2.0.1 Mulliken exchange and bond-order correction. Adapted from
!> axtb 296b286 exchange.rs and response.rs, Froitzheim et al.,
!> doi:10.26434/chemrxiv-2025-bjxvt.
module xtb_gxtb_exchange
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_blas, only : mctc_gemm
   use xtb_gxtb_basis, only : gxtb_basis
   use xtb_gxtb_electrostatics, only : pair_radius,spin_index
   use xtb_gxtb_v201, only : fock_shell_hubbard,hubbard,fock_avg_exp,pg_fock_offdiag, &
      & fock_cscale,fock_crad,onecx,pg_fock_kq
   implicit none
   private
   public :: exchange_terms, exchange_kernel, exchange_tangent, exchange_mixed
contains

!> Evaluate the mixed second directional derivative of exchange and bond-order
!> energies. Density matrices are fixed; overlap and shell-charge derivatives
!> are supplied through second order. Coordinates and derivatives are in bohr.
subroutine exchange_mixed(z,xyz,b,p,m,s,q,dx,dy,sx,sy,sxy,qx,qy,qxy,e)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),p(:,:),m(:,:),s(:,:),q(:),dx(:,:),dy(:,:), &
      & sx(:,:),sy(:,:),sxy(:,:),qx(:),qy(:),qxy(:)
   type(gxtb_basis), intent(in) :: b
   real(wp), intent(out) :: e(2)
   real(wp), allocatable :: den(:,:),ps(:,:),psx(:,:),psy(:,:),psxy(:,:), &
      & sps(:,:),spsx(:,:),spsy(:,:),spsxy(:,:)
   real(wp) :: coeff(2),cx(2),cy(2),cxy(2),rv(3),ux(3),uy(3),dgdr,dbdr
   real(wp), allocatable :: gx(:,:),bo(:,:),lam(:,:),dg(:,:),db(:,:),gg(:,:),bb(:,:)
   real(wp) :: r,rx,ry,rxy,ki,kj,dl,dr,k1,k2,k3,k1x,k1y,k1xy, &
      & k3x,k3y,k3xy,k2x,k2y,k2xy,t1,t1x,t1y,t1xy,t2,t2x,t2y,t2xy, &
      & t3,t3x,t3y,t3xy,t4,t4x,t4y,t4xy
   integer :: i,j,a,c,sh_i,sh_j,l,n,ich
   n=b%nao
   allocate(den(n,n),ps(n,n),psx(n,n),psy(n,n),psxy(n,n),sps(n,n),spsx(n,n), &
      & spsy(n,n),spsxy(n,n))
   e=0.0_wp
   call exchange_coefficients(z,xyz,b,gx,bo,lam,.true.,dg,db,gg,bb)
   do ich=1,2
      if (ich==2.and.all(m==0._wp)) cycle
      den=p
      if (ich==2) den=m
      call mctc_gemm(den,s,ps)
      call mctc_gemm(den,sx,psx)
      call mctc_gemm(den,sy,psy)
      call mctc_gemm(den,sxy,psxy)
      call mctc_gemm(s,ps,sps)
      call mctc_gemm(sx,ps,spsx)
      call mctc_gemm(s,psx,spsx,beta=1.0_wp)
      call mctc_gemm(sy,ps,spsy)
      call mctc_gemm(s,psy,spsy,beta=1.0_wp)
      call mctc_gemm(sxy,ps,spsxy)
      call mctc_gemm(sx,psy,spsxy,beta=1.0_wp)
      call mctc_gemm(sy,psx,spsxy,beta=1.0_wp)
      call mctc_gemm(s,psxy,spsxy,beta=1.0_wp)
      do j=1,n
         sh_j=b%ao_shell(j); c=b%shell_atom(sh_j)
         kj=pg_fock_kq(b%scf(sh_j)%l+1)
         do i=1,n
            sh_i=b%ao_shell(i); a=b%shell_atom(sh_i)
            l=b%scf(sh_i)%l; ki=pg_fock_kq(l+1)
            rv=xyz(:,a)-xyz(:,c)
            r=norm2(rv)
            rx=0.0_wp; ry=0.0_wp; rxy=0.0_wp
            if (a/=c) then
               ux=dx(:,a)-dx(:,c); uy=dy(:,a)-dy(:,c)
               rx=dot_product(rv,ux)/r
               ry=dot_product(rv,uy)/r
               rxy=(dot_product(ux,uy)-rx*ry)/r
            end if
            coeff=[gx(sh_i,sh_j),bo(a,c)]
            dgdr=dg(sh_i,sh_j); dbdr=db(a,c)
            cx=[dgdr,dbdr]*rx; cy=[dgdr,dbdr]*ry
            cxy=[dgdr,dbdr]*rxy+[gg(sh_i,sh_j),bb(a,c)]*rx*ry
            dl=-lam(sh_i,sh_j)/16; dr=0._wp
            if (sh_i==sh_j.and.l>0) dr=lam(sh_i,sh_j)/(8*(2*l+1))
            k1=coeff(1)+dr*(1-ki*q(sh_i))
            k3=dl*(1-0.5_wp*(ki*q(sh_i)+kj*q(sh_j)))
            k1x=cx(1)-dr*ki*qx(sh_i)
            k1y=cy(1)-dr*ki*qy(sh_i)
            k1xy=cxy(1)-dr*ki*qxy(sh_i)
            k3x=-0.5_wp*dl*(ki*qx(sh_i)+kj*qx(sh_j))
            k3y=-0.5_wp*dl*(ki*qy(sh_i)+kj*qy(sh_j))
            k3xy=-0.5_wp*dl*(ki*qxy(sh_i)+kj*qxy(sh_j))
            k2=k1+k3; k2x=k1x+k3x; k2y=k1y+k3y; k2xy=k1xy+k3xy
            t1=ps(i,j)*ps(j,i)
            t1x=psx(i,j)*ps(j,i)+ps(i,j)*psx(j,i)
            t1y=psy(i,j)*ps(j,i)+ps(i,j)*psy(j,i)
            t1xy=psxy(i,j)*ps(j,i)+psx(i,j)*psy(j,i)+psy(i,j)*psx(j,i)+ps(i,j)*psxy(j,i)
            t2=den(i,j)*sps(i,j)
            t2x=den(i,j)*spsx(i,j); t2y=den(i,j)*spsy(i,j); t2xy=den(i,j)*spsxy(i,j)
            t3=ps(i,j)**2
            t3x=2*ps(i,j)*psx(i,j); t3y=2*ps(i,j)*psy(i,j)
            t3xy=2*(psx(i,j)*psy(i,j)+ps(i,j)*psxy(i,j))
            t4=den(i,i)*sps(j,j)+ps(i,i)*ps(j,j)
            t4x=den(i,i)*spsx(j,j)+psx(i,i)*ps(j,j)+ps(i,i)*psx(j,j)
            t4y=den(i,i)*spsy(j,j)+psy(i,i)*ps(j,j)+ps(i,i)*psy(j,j)
            t4xy=den(i,i)*spsxy(j,j)+psxy(i,i)*ps(j,j)+psx(i,i)*psy(j,j)+ &
               & psy(i,i)*psx(j,j)+ps(i,i)*psxy(j,j)
            e(1)=e(1)+k1xy*t1+k1x*t1y+k1y*t1x+k1*t1xy+ &
               & k2xy*t2+k2x*t2y+k2y*t2x+k2*t2xy+ &
               & k3xy*(t3+t4)+k3x*(t3y+t4y)+k3y*(t3x+t4x)+k3*(t3xy+t4xy)
            e(2)=e(2)+0.5_wp*(cxy(2)*t1+cx(2)*t1y+cy(2)*t1x+coeff(2)*t1xy)
         end do
      end do
   end do
end subroutine exchange_mixed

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
   real(wp), allocatable :: gx(:,:),bo(:,:),lam(:,:),dq(:),dg(:,:),db(:,:)
   integer :: i,j,n
   n=b%nao
   allocate(dq(b%nsh),fp(n,n,2),fm(n,n,2))
   if (present(ds)) ds=0.0_wp
   if (present(grad)) grad=0.0_wp
   call exchange_coefficients(z,xyz,b,gx,bo,lam,present(grad),dg,db)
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
   do i=1,n
      do j=1,n
         fp(i,j,1)=fp(i,j,1)-0.5_wp*s(i,j)*(dq(b%ao_shell(i))+dq(b%ao_shell(j)))
      end do
   end do
end subroutine

!> Common shell and atom couplings for the Fock build and its linearization.
subroutine exchange_coefficients(z,xyz,b,gx,bo,lam,with_grad,dg,db,gg,bb)
   real(wp), allocatable, optional, intent(out) :: gg(:,:),bb(:,:)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:)
   type(gxtb_basis), intent(in) :: b
   real(wp), allocatable, intent(out) :: gx(:,:),bo(:,:),lam(:,:)
   logical, intent(in) :: with_grad
   real(wp), allocatable, optional, intent(out) :: dg(:,:),db(:,:)
   real(wp), allocatable :: u(:),xi(:)
   real(wp) :: damp,den,num,eta,g,r,kap,rv,rc
   integer :: i,j,a,c,k,l,t
   allocate(gx(b%nsh,b%nsh),bo(b%nat,b%nat),lam(b%nsh,b%nsh),u(b%nsh),xi(b%nsh))
   if (present(dg)) allocate(dg(b%nsh,b%nsh),source=0.0_wp)
   if (present(db)) allocate(db(b%nat,b%nat),source=0.0_wp)
   if (present(gg)) allocate(gg(b%nsh,b%nsh),source=0._wp)
   if (present(bb)) allocate(bb(b%nat,b%nat),source=0._wp)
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
            if (with_grad) then
               db(a,c)=-0.5_wp*(fock_cscale(z(a))+fock_cscale(z(c)))*exp(-((rc-r)/rv)**2)/(sqrt(acos(-1.0_wp))*rv)
               db(c,a)=db(a,c)
               if (present(bb)) then
                  bb(a,c)=2*(rc-r)*db(a,c)/rv**2
                  bb(c,a)=bb(a,c)
               end if
            end if
         end if
         g=max(xi(i),xi(j))
         eta=(u(i)*u(j))**(g/2)*(2/(u(i)+u(j)))**(g-1)
         g=merge(1.3826597204_wp,sqrt(pg_fock_offdiag(l)*pg_fock_offdiag(t)),i==j)
         gx(i,j)=-0.125_wp*(0.15_wp+0.85_wp*erf(0.2_wp*r))/(r+exp(-kap*r)/(eta*g))
         gx(j,i)=gx(i,j)
         if (with_grad.and.a/=c) then
            damp=exp(-kap*r)/(eta*g)
            den=r+damp
            num=0.34_wp*exp(-(0.2_wp*r)**2)/sqrt(acos(-1.0_wp))
            dg(i,j)=(-0.125_wp*num-gx(i,j)*(1-kap*damp))/den
            dg(j,i)=dg(i,j)
            if (present(gg)) then
               ! Differentiate den*gx twice; num is the first derivative
               ! of the undamped erf numerator before the -1/8 factor.
               gg(i,j)=(0.01_wp*r*num-2*dg(i,j)*(1-kap*damp)-gx(i,j)*kap**2*damp)/den
               gg(j,i)=gg(i,j)
            end if
         end if
      end do
   end do
end subroutine exchange_coefficients

!> Directional derivative of the fixed-geometry exchange Fock matrices.
!> The density and shell-charge directions are propagated analytically through
!> the products and charge-dependent coefficients of exchange_terms.
subroutine exchange_kernel(z,xyz,b,s,q,p,m,dq,dp,dm,dfp,dfm)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),s(:,:),q(:),p(:,:),m(:,:),dq(:),dp(:,:),dm(:,:)
   type(gxtb_basis), intent(in) :: b
   real(wp), intent(out) :: dfp(:,:,:),dfm(:,:,:)
   real(wp), allocatable :: gx(:,:),bo(:,:),lam(:,:),ddq(:),ddm(:)
   integer :: i,j,n
   n=b%nao
   allocate(ddq(b%nsh),ddm(b%nsh))
   call exchange_coefficients(z,xyz,b,gx,bo,lam,.false.)
   call channel_direction(b,s,p,q,gx,bo,lam,dq,dp,dfp,ddq)
   call channel_direction(b,s,m,q,gx,bo,lam,dq,dm,dfm,ddm)
   do i=1,n
      do j=1,n
         dfp(i,j,1)=dfp(i,j,1)-0.5_wp*s(i,j)*(ddq(b%ao_shell(i))+ddq(b%ao_shell(j))+ &
            & ddm(b%ao_shell(i))+ddm(b%ao_shell(j)))
      end do
   end do
end subroutine

!> Exact geometry directional derivative of both exchange Fock slots at fixed P/M.
!> Includes overlap, shell charge, MFX kernel and bond-order kernel changes;
!> coefficient formulas follow axtb 296b286 exchange.rs.
subroutine exchange_tangent(z,xyz,b,s,q,p,m,dx,ds,dq,dfp,dfm)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),s(:,:),q(:),p(:,:),m(:,:),dx(:,:),ds(:,:),dq(:)
   type(gxtb_basis), intent(in) :: b
   real(wp), intent(out) :: dfp(:,:,:),dfm(:,:,:)
   real(wp), allocatable :: gx(:,:),bo(:,:),lam(:,:),dg(:,:),db(:,:)
   real(wp), allocatable :: vqp(:),vqm(:),dvqp(:),dvqm(:)
   real(wp) :: dr
   integer :: i,j,a,c,n
   n=b%nao
   allocate(vqp(b%nsh),vqm(b%nsh),dvqp(b%nsh),dvqm(b%nsh))
   call exchange_coefficients(z,xyz,b,gx,bo,lam,.true.,dg,db)
   do i=1,b%nsh
      a=b%shell_atom(i)
      do j=1,b%nsh
         c=b%shell_atom(j)
         if (a==c) then
            dg(i,j)=0.0_wp
         else
            dr=dot_product(xyz(:,a)-xyz(:,c),dx(:,a)-dx(:,c))/norm2(xyz(:,a)-xyz(:,c))
            dg(i,j)=dg(i,j)*dr
         end if
      end do
   end do
   do i=1,b%nat
      do j=1,b%nat
         if (i==j) then
            db(i,j)=0.0_wp
         else
            dr=dot_product(xyz(:,i)-xyz(:,j),dx(:,i)-dx(:,j))/norm2(xyz(:,i)-xyz(:,j))
            db(i,j)=db(i,j)*dr
         end if
      end do
   end do
   call channel_geometry_direction(b,s,p,q,gx,bo,lam,dg,db,dq,ds,dfp,vqp,dvqp)
   call channel_geometry_direction(b,s,m,q,gx,bo,lam,dg,db,dq,ds,dfm,vqm,dvqm)
   do i=1,n
      do j=1,n
         dfp(i,j,1)=dfp(i,j,1)-0.5_wp*(ds(i,j)*(vqp(b%ao_shell(i))+vqp(b%ao_shell(j))+ &
            & vqm(b%ao_shell(i))+vqm(b%ao_shell(j)))+s(i,j)*(dvqp(b%ao_shell(i))+ &
            & dvqp(b%ao_shell(j))+dvqm(b%ao_shell(i))+dvqm(b%ao_shell(j))))
      end do
   end do
end subroutine exchange_tangent

!> Directional derivative of one channel's Fock and shell-charge potential.
subroutine channel_geometry_direction(b,s,p,q,gx,bo,lam,dg,db,dq,ds,df,vsh,dvsh)
   type(gxtb_basis), intent(in) :: b
   real(wp), intent(in) :: s(:,:),p(:,:),q(:),gx(:,:),bo(:,:),lam(:,:),dg(:,:),db(:,:)
   real(wp), intent(in) :: dq(:),ds(:,:)
   real(wp), intent(out) :: df(:,:,:),vsh(:),dvsh(:)
   real(wp), allocatable :: ps(:,:),sps(:,:),dps(:,:),dsps(:,:),baseacc(:,:),dacc(:,:), &
      & basesacc(:,:),dsacc(:,:),basef2(:,:),tmp(:,:),basefinal(:,:)
   real(wp) :: k1,k2,k3,ki,kj,dl,dr,dk1,dk2,dk3
   real(wp) :: x1,x2,x3,x4,y1,y2,y3,y4
   integer :: i,j,h,k,a,c,l,n
   n=b%nao
   allocate(ps(n,n),sps(n,n),dps(n,n),dsps(n,n),baseacc(n,n),dacc(n,n),basesacc(n,n), &
      & dsacc(n,n),basef2(n,n),tmp(n,n),basefinal(n,n))
   call mctc_gemm(p,s,ps)
   call mctc_gemm(s,ps,sps)
   call mctc_gemm(p,ds,dps)
   call mctc_gemm(ds,ps,dsps)
   call mctc_gemm(s,dps,dsps,beta=1.0_wp)
   df=0.0_wp; vsh=0.0_wp; dvsh=0.0_wp
   baseacc=0.0_wp; dacc=0.0_wp; basesacc=0.0_wp; dsacc=0.0_wp
   basef2=0.0_wp
   do j=1,n
      k=b%ao_shell(j); c=b%shell_atom(k); kj=pg_fock_kq(b%scf(k)%l+1)
      do i=1,n
         h=b%ao_shell(i); a=b%shell_atom(h); l=b%scf(h)%l; ki=pg_fock_kq(l+1)
         x1=ps(i,j)*ps(j,i); x2=p(i,j)*sps(i,j); x3=ps(i,j)**2
         x4=p(i,i)*sps(j,j)+ps(i,i)*ps(j,j)
         y1=dps(i,j)*ps(j,i)+ps(i,j)*dps(j,i)
         y2=p(i,j)*dsps(i,j)
         y3=2*ps(i,j)*dps(i,j)
         y4=p(i,i)*dsps(j,j)+dps(i,i)*ps(j,j)+ps(i,i)*dps(j,j)
         df(i,j,2)=db(a,c)*ps(j,i)+bo(a,c)*dps(j,i)
         basef2(i,j)=bo(a,c)*ps(j,i)
         dl=-lam(h,k)/16; dr=0.0_wp
         if (h==k.and.l>0) dr=lam(h,k)/(8*(2*l+1))
         k3=dl*(1-0.5_wp*(ki*q(h)+kj*q(k)))
         dk3=-0.5_wp*dl*(ki*dq(h)+kj*dq(k))
         k1=gx(h,k)+dr*(1-ki*q(h)); dk1=dg(h,k)-dr*ki*dq(h)
         k2=k1+k3; dk2=dk1+dk3
         vsh(h)=vsh(h)-ki*(dr*(x1+x2)+0.5_wp*dl*(x2+x3+x4))
         vsh(k)=vsh(k)-kj*0.5_wp*dl*(x2+x3+x4)
         dvsh(h)=dvsh(h)-ki*(dr*(y1+y2)+0.5_wp*dl*(y2+y3+y4))
         dvsh(k)=dvsh(k)-kj*0.5_wp*dl*(y2+y3+y4)
         df(i,j,1)=df(i,j,1)+dk2*sps(i,j)+k2*dsps(i,j)
         df(i,i,1)=df(i,i,1)+dk3*sps(j,j)+k3*dsps(j,j)
         baseacc(i,j)=baseacc(i,j)+2*(k1*ps(j,i)+k3*ps(i,j))
         dacc(i,j)=dacc(i,j)+2*(dk1*ps(j,i)+k1*dps(j,i)+dk3*ps(i,j)+k3*dps(i,j))
         baseacc(i,i)=baseacc(i,i)+2*k3*ps(j,j)
         dacc(i,i)=dacc(i,i)+2*(dk3*ps(j,j)+k3*dps(j,j))
         basesacc(i,j)=basesacc(i,j)+k2*p(i,j)
         basesacc(j,j)=basesacc(j,j)+k3*p(i,i)
         dsacc(i,j)=dsacc(i,j)+dk2*p(i,j)
         dsacc(j,j)=dsacc(j,j)+dk3*p(i,i)
      end do
   end do
   ! Adjoint of PS contributes baseacc*S, not S*baseacc*S.
   call mctc_gemm(dacc,s,df(:,:,1),beta=1.0_wp)
   call mctc_gemm(baseacc,ds,df(:,:,1),beta=1.0_wp)
   call mctc_gemm(s,basesacc,basefinal)
   call mctc_gemm(ds,basesacc,tmp)
   call mctc_gemm(s,dsacc,tmp,beta=1.0_wp)
   call mctc_gemm(tmp,s,df(:,:,1),beta=1.0_wp)
   call mctc_gemm(basefinal,ds,df(:,:,1),beta=1.0_wp)
   call mctc_gemm(df(:,:,2),s,tmp)
   call mctc_gemm(basef2,ds,tmp,beta=1.0_wp)
   df(:,:,2)=0.5_wp*(tmp+transpose(tmp))
   df(:,:,1)=0.5_wp*(df(:,:,1)+transpose(df(:,:,1)))
end subroutine channel_geometry_direction

!> Linearize one channel's Fock and shell-charge potential at fixed geometry.
subroutine channel_direction(b,s,p,q,gx,bo,lam,dq,dp,df,ddq)
   type(gxtb_basis), intent(in) :: b
   real(wp), intent(in) :: s(:,:),p(:,:),q(:),gx(:,:),bo(:,:),lam(:,:),dq(:),dp(:,:)
   real(wp), intent(out) :: df(:,:,:),ddq(:)
   real(wp), allocatable :: ps(:,:),sps(:,:),dps(:,:),dsps(:,:),d2ps(:,:),d2sps(:,:),tmp(:,:)
   real(wp) :: k1,k2,k3,kb,ki,kj,dl,dr,dk1,dk2,dk3
   real(wp) :: x1,x2,x3,x4
   integer :: i,j,h,k,a,c,l,n
   n=b%nao
   allocate(ps(n,n),sps(n,n),dps(n,n),dsps(n,n),d2ps(n,n),d2sps(n,n),tmp(n,n))
   call mctc_gemm(p,s,ps)
   call mctc_gemm(s,ps,sps)
   call mctc_gemm(dp,s,dps)
   call mctc_gemm(s,dps,dsps)
   df=0.0_wp
   ddq=0.0_wp
   d2ps=0.0_wp
   d2sps=0.0_wp
   do j=1,n
      k=b%ao_shell(j)
      c=b%shell_atom(k)
      kj=pg_fock_kq(b%scf(k)%l+1)
      do i=1,n
         h=b%ao_shell(i)
         a=b%shell_atom(h)
         l=b%scf(h)%l
         ki=pg_fock_kq(l+1)
         x1=dps(i,j)*ps(j,i)+ps(i,j)*dps(j,i)
         x2=dp(i,j)*sps(i,j)+p(i,j)*dsps(i,j)
         x3=2*ps(i,j)*dps(i,j)
         x4=dp(i,i)*sps(j,j)+p(i,i)*dsps(j,j)+dps(i,i)*ps(j,j)+ps(i,i)*dps(j,j)
         kb=0.5_wp*bo(a,c)
         df(i,j,2)=2*kb*dps(j,i)
         dl=-lam(h,k)/16
         dr=0.0_wp
         if (h==k.and.l>0) dr=lam(h,k)/(8*(2*l+1))
         k3=dl*(1-0.5_wp*(ki*q(h)+kj*q(k)))
         dk3=-0.5_wp*dl*(ki*dq(h)+kj*dq(k))
         dk1=-dr*ki*dq(h)
         k1=gx(h,k)+dr*(1-ki*q(h))
         k2=k1+k3
         dk2=dk1+dk3
         ddq(h)=ddq(h)-ki*(dr*(x1+x2)+0.5_wp*dl*(x2+x3+x4))
         ddq(k)=ddq(k)-kj*0.5_wp*dl*(x2+x3+x4)
         df(i,j,1)=df(i,j,1)+dk2*sps(i,j)+k2*dsps(i,j)
         df(i,i,1)=df(i,i,1)+dk3*sps(j,j)+k3*dsps(j,j)
         d2ps(i,j)=d2ps(i,j)+2*(dk1*ps(j,i)+k1*dps(j,i)+dk3*ps(i,j)+k3*dps(i,j))
         d2ps(i,i)=d2ps(i,i)+2*(dk3*ps(j,j)+k3*dps(j,j))
         d2sps(i,j)=d2sps(i,j)+dk2*p(i,j)+k2*dp(i,j)
         d2sps(j,j)=d2sps(j,j)+dk3*p(i,i)+k3*dp(i,i)
      end do
   end do
   call mctc_gemm(s,d2sps,d2ps,beta=1.0_wp)
   call mctc_gemm(d2ps,s,df(:,:,1),beta=1.0_wp)
   call mctc_gemm(df(:,:,2),s,tmp)
   df(:,:,2)=0.5_wp*(tmp+transpose(tmp))
   df(:,:,1)=0.5_wp*(df(:,:,1)+transpose(df(:,:,1)))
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
