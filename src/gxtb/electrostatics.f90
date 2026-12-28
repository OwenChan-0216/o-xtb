! SPDX-License-Identifier: LGPL-3.0-or-later
!> Fixed-density g-xTB 2.0.1 terms (Froitzheim et al., doi:10.26434/chemrxiv-2025-bjxvt).
!> Adapted from axtb 296b286: mulliken.rs, coulomb.rs, repulsion.rs.
module xtb_gxtb_electrostatics
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_constants, only : pi
   use mctc_io_convert, only : aatoau
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_v201, only : ref_occ,zeff_shell,ipea,shell_hubbard,hubbard,hubbard_deriv, &
      & pg_tb3_kshell,pg_tb4_kshell,wll_scale,spin_w0,rep_zeff,rep_q,rep_k1,rep_roffset,rvdw_scale,nshell
   use xtb_gxtb_shared, only : vdw_rad_packed
   use xtb_gxtb_basis, only : gxtb_basis
   use xtb_gxtb_matrices, only : gxtb_moments
   implicit none
   private
   public :: electrostatic_terms, pair_radius, spin_index
   integer, parameter :: spin_index(4,4)=reshape([1,2,3,4,2,5,6,7,3,6,8,9,4,7,9,10],[4,4])
   !> Mulliken values and their conjugate potentials in atomic units.
   type, public :: moment_state
      real(wp), allocatable :: q(:),qa(:),dip(:,:),quad(:,:),vsh(:),spin(:),vd(:,:),vq(:,:),dscale(:)
   end type
   real(wp), parameter :: light=0.012098131381864387_wp,heavy=0.008544252691968662_wp
   real(wp), parameter :: coeff(*)=[0.3405910191_wp,0.1691310614_wp,0.074034339_wp,-0.02_wp]
   real(wp), parameter :: slope(*)=[0.5_wp,1.0_wp,1.0_wp,1.0_wp]
   public :: electrostatic_gradient, electrostatic_kernel, electrostatic_tangent, fixed_moment_mixed
contains

!> Model-scaled D3 radius in bohr (CODATA 2018, as in the reference program).
pure real(wp) function pair_radius(a,b) result(rv)
   integer, intent(in) :: a,b
   integer :: hi
   hi=max(a,b)
   rv=vdw_rad_packed(hi*(hi-1)/2+min(a,b))*aatoau*0.5_wp*(rvdw_scale(a)+rvdw_scale(b))
end function

!> Fixed real symmetric total and spin densities P=Pa+Pb and M=Pa-Pb.
!> Outputs in Eh: orders 1:4, repulsion, AES (derivatives wrt P), spin
!> (derivative wrt M). For alpha/beta combine with +/- the spin derivative.
!> Supply P3 scale factors and P2 moments for the same geometry (bohr).
!> For the zero-density initial Fock only, supply EEQ-BC charges in e.
subroutine electrostatic_terms(env,z,xyz,scale,b,ints,p,m,e,f,shell_charge,atom_charge,guess,state)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),scale(:,:),p(:,:),m(:,:)
   type(gxtb_basis), intent(in) :: b
   type(gxtb_moments), intent(in) :: ints
   real(wp), intent(out) :: e(7)
   real(wp), allocatable, optional, intent(out) :: shell_charge(:),atom_charge(:)
   real(wp), optional, intent(in) :: guess(:)
   type(moment_state), optional, intent(out) :: state
   real(wp), allocatable, intent(out) :: f(:,:,:)
   real(wp), allocatable :: q(:),mag(:),qa(:),dip(:,:),quad(:,:),vs(:,:),va(:,:),vd(:,:),vq(:,:)
   real(wp) :: s
   integer :: n,h,l,i,j,a,k,u,v
   n=size(z)
   h=b%nsh
   l=b%nao
   e=0.0_wp
   if (n<1.or.b%nat/=n.or.any(z<1).or.any(z>size(nshell)).or.any(shape(xyz)/=[3,n]) &
      & .or.any(shape(scale)/=[n,4]).or.any(shape(p)/=[l,l]).or.any(shape(m)/=[l,l]) &
      & .or..not.allocated(ints%s).or..not.allocated(ints%dipole).or..not.allocated(ints%quadrupole)) then
      call env%error('Invalid fixed-density inputs','electrostatic_terms')
      return
   end if
   if (any(shape(ints%s)/=[l,l]).or.any(shape(ints%dipole)/=[l,l,3]).or.any(shape(ints%quadrupole)/=[l,l,6]) &
      & .or.any(b%first_shell(2:)-b%first_shell(:n)/=nshell(z)).or..not.all(ieee_is_finite(p)) &
      & .or..not.all(ieee_is_finite(m)).or..not.all(ieee_is_finite(xyz)).or..not.all(ieee_is_finite(scale))) then
      call env%error('Inconsistent AO layout or nonfinite inputs','electrostatic_terms')
      return
   end if
   if (maxval(abs(p-transpose(p)))>1.e-12_wp.or.maxval(abs(m-transpose(m)))>1.e-12_wp) then
      call env%error('Expected symmetric density matrices','electrostatic_terms')
      return
   end if
   allocate(q(h),mag(h),qa(n),dip(3,n),quad(6,n),vs(h,7),va(n,2),vd(3,n),vq(6,n),f(l,l,7))
   dip=0.0_wp
   quad=0.0_wp
   mag=0.0_wp
   qa=0.0_wp
   do i=1,h
      a=b%shell_atom(i)
      q(i)=ref_occ(i-b%first_shell(a)+1,z(a))
      do u=b%first_ao(i),b%first_ao(i+1)-1
         do v=1,l
            q(i)=q(i)-p(u,v)*ints%s(u,v)
            mag(i)=mag(i)+m(u,v)*ints%s(u,v)
            dip(:,a)=dip(:,a)-p(u,v)*ints%dipole(u,v,:)
            quad(:,a)=quad(:,a)-p(u,v)*ints%quadrupole(u,v,:)
         end do
      end do
      qa(a)=qa(a)+q(i)
   end do
   if (present(guess)) then
      if (size(guess)/=n.or.any(p/=0.0_wp).or.any(m/=0.0_wp).or.any(qa<=0.0_wp)) then
         call env%error('Invalid zero-density EEQ-BC guess','electrostatic_terms')
         return
      end if
      do i=1,h
         a=b%shell_atom(i)
         q(i)=q(i)/qa(a)*guess(a)
      end do
      qa=guess
   end if
   if (present(shell_charge)) shell_charge=q
   if (present(atom_charge)) atom_charge=qa
   vs=0.0_wp
   call isotropic(z,xyz,scale,b,q,qa,mag,e,vs)
   call atomic_pairs(env,z,xyz,scale,qa,dip,quad,e,va,vd,vq,state)
   block
      logical :: failed
      call env%check(failed)
      if (failed) return
   end block
   do i=1,h
      a=b%shell_atom(i)
      vs(i,5:6)=va(a,:)
   end do
   if (present(state)) then
      state%q=q
      state%qa=qa
      state%dip=dip
      state%quad=quad
      state%vsh=sum(vs(:,:6),dim=2)
      state%spin=vs(:,7)
      state%vd=vd
      state%vq=vq
   end if
   do u=1,l
      i=b%ao_shell(u)
      a=b%shell_atom(i)
      do v=1,u
         j=b%ao_shell(v)
         k=b%shell_atom(j)
         s=0.5_wp*ints%s(u,v)
         f(u,v,:6)=-s*(vs(i,:6)+vs(j,:6))
         f(u,v,7)=s*(vs(i,7)+vs(j,7))
         f(u,v,6)=f(u,v,6)-0.5_wp*(dot_product(vd(:,a),ints%dipole(u,v,:))+dot_product(vd(:,k),ints%dipole(v,u,:)) &
            & +dot_product(vq(:,a),ints%quadrupole(u,v,:))+dot_product(vq(:,k),ints%quadrupole(v,u,:)))
         f(v,u,:)=f(u,v,:)
      end do
   end do
end subroutine

!> Directional density derivative of the seven electrostatic Fock slots at fixed geometry.
!> The linearization follows the 2.0.1 response kernel in axtb response.rs (296b286).
subroutine electrostatic_kernel(env,z,xyz,scale,b,ints,p,dp,dm,df,qs,qa,dqs,dqa)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),scale(:,:),p(:,:),dp(:,:),dm(:,:)
   type(gxtb_basis), intent(in) :: b
   type(gxtb_moments), intent(in) :: ints
   real(wp), intent(out) :: df(:,:,:)
   real(wp), allocatable, intent(out) :: qs(:),qa(:),dqs(:),dqa(:)
   real(wp), allocatable :: dq(:),dmag(:),ddip(:,:),dquad(:,:)
   real(wp) :: dvs(b%nsh,7),dva(b%nat,2),d_vd(3,b%nat),d_vq(6,b%nat)
   real(wp) :: mu(b%nsh),g3(b%nsh),g4(b%nsh),dfac,ddf,mq,dmq,eta,r,gamma,tau,w
   real(wp) :: x,am,ap,e0(7),s
   logical :: failed
   integer :: n,h,l,i,j,a,c,ksh,u,vv,ao1,ao2,ash1,ash2
   n=size(z); h=b%nsh; l=b%nao
   df=0.0_wp
   ! Only the shell/atomic reference charges enter the nonlinear part.
   ! Neither reference spin nor reference multipoles enter its derivative.
   allocate(qs(h),qa(n),dq(h),dmag(h),ddip(3,n),dquad(6,n),dqs(h),dqa(n))
   qa=0.0_wp
   dq=0.0_wp; dmag=0.0_wp; ddip=0.0_wp; dquad=0.0_wp; dqa=0.0_wp
   do i=1,h
      a=b%shell_atom(i)
      qs(i)=ref_occ(i-b%first_shell(a)+1,z(a))
      do u=b%first_ao(i),b%first_ao(i+1)-1
         do vv=1,l
            dq(i)=dq(i)-dp(u,vv)*ints%s(u,vv)
            qs(i)=qs(i)-p(u,vv)*ints%s(u,vv)
            dmag(i)=dmag(i)+dm(u,vv)*ints%s(u,vv)
            ddip(:,a)=ddip(:,a)-dp(u,vv)*ints%dipole(u,vv,:)
            dquad(:,a)=dquad(:,a)-dp(u,vv)*ints%quadrupole(u,vv,:)
         end do
      end do
      qa(a)=qa(a)+qs(i)
      dqa(a)=dqa(a)+dq(i)
   end do
   dqs=dq
   dvs=0.0_wp
   do i=1,h
      a=b%shell_atom(i); ksh=i-b%first_shell(a)+1
      mu(i)=ipea(ksh,z(a))*scale(a,2)
      g3(i)=hubbard_deriv(z(a))*pg_tb3_kshell(b%scf(i)%l+1)
      g4(i)=0.036_wp*pg_tb4_kshell(b%scf(i)%l+1)
   end do
   do i=1,h
      a=b%shell_atom(i)
      am=qa(a)-0.666666666_wp; ap=qa(a)+0.666666666_wp
      dfac=0.025_wp*(exp(-am*am)+exp(-ap*ap))/sqrt(pi)
      ddf=-0.05_wp*(am*exp(-am*am)+ap*exp(-ap*ap))/sqrt(pi)*dqa(a)
      mq=0; dmq=0
      do j=1,h
         if (b%shell_atom(j)==a) then
            mq=mq+mu(j)*qs(j); dmq=dmq+mu(j)*dq(j)
         end if
      end do
      dvs(i,1)=mu(i)*dfac*dqa(a)+dmq*dfac+mq*ddf
      do j=1,h
         c=b%shell_atom(j)
         eta=2/(1/(shell_hubbard(i-b%first_shell(a)+1,z(a))*hubbard(z(a))*scale(a,3)) &
            & +1/(shell_hubbard(j-b%first_shell(c)+1,z(c))*hubbard(z(c))*scale(c,3)))
         r=norm2(xyz(:,a)-xyz(:,c))
         gamma=1/(r+exp(-0.294621155_wp*r)/eta)
         dvs(i,2)=dvs(i,2)+gamma*dq(j)
         if (a==c) then
            tau=-0.2093327496_wp*eta**2
            w=wll_scale(z(a))*spin_w0(spin_index(b%scf(i)%l+1,b%scf(j)%l+1),z(a))
            dvs(i,7)=dvs(i,7)+w*dmag(j)
         else
            x=r/eta; tau=2.3_wp*x*(1-0.65_wp*x)*exp(-1.3_wp*x)
         end if
         dvs(i,3)=dvs(i,3)+2*tau*(g3(j)*qs(j)*dq(j)+g3(i)*(dq(i)*qs(j)+qs(i)*dq(j)))/3
      end do
      dvs(i,4)=g4(i)*qs(i)**2*dq(i)/2
   end do
   ! AES is linear in atomic (not shell) moments; only the constant
   ! repulsion charge offset must be omitted in this application.
   e0=0.0_wp
   call atomic_pairs(env,z,xyz,scale,dqa,ddip,dquad,e0,dva,d_vd,d_vq,variation=.true.)
   call env%check(failed)
   if (failed) return
   do i=1,h
      a=b%shell_atom(i)
      dvs(i,5:6)=dva(a,:)
   end do
   do u=1,l
      ash1=b%ao_shell(u); ao1=b%shell_atom(ash1)
      do vv=1,u
         ash2=b%ao_shell(vv); ao2=b%shell_atom(ash2)
         s=0.5_wp*ints%s(u,vv)
         df(u,vv,:6)=-s*(dvs(ash1,:6)+dvs(ash2,:6))
         df(u,vv,7)=s*(dvs(ash1,7)+dvs(ash2,7))
         df(u,vv,6)=df(u,vv,6)-0.5_wp*(dot_product(d_vd(:,ao1),ints%dipole(u,vv,:)) &
            & +dot_product(d_vd(:,ao2),ints%dipole(vv,u,:))+dot_product(d_vq(:,ao1),ints%quadrupole(u,vv,:)) &
            & +dot_product(d_vq(:,ao2),ints%quadrupole(vv,u,:)))
         df(vv,u,:)=df(u,vv,:)
      end do
   end do
end subroutine

!> Directional geometry derivative of the fixed-density electrostatic Fock matrix.
!> dx is in bohr and dscale is the already chained directional CN response.
subroutine electrostatic_tangent(env,z,xyz,scale,b,ints,p,m,dx,dscale,dints,df,qs,qa,dqs,dqa,potential)
   type(moment_state), optional, intent(out) :: potential
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),scale(:,:),p(:,:),m(:,:),dx(:,:),dscale(:,:)
   type(gxtb_basis), intent(in) :: b
   type(gxtb_moments), intent(in) :: ints,dints
   real(wp), intent(out) :: df(:,:,:)
   real(wp), allocatable, intent(out) :: qs(:),qa(:),dqs(:),dqa(:)
   real(wp), allocatable :: dq(:),dmqsh(:),dip(:,:),ddip(:,:),quad(:,:),dquad(:,:)
   real(wp), allocatable :: vs(:,:),dvs(:,:),va(:,:),dva(:,:),vd(:,:),dvd(:,:),vq(:,:),dvq(:,:)
   real(wp) :: mu(b%nsh),dmu(b%nsh),u(b%nsh),du(b%nsh),g3(b%nsh),g4(b%nsh),mq(b%nat),dmq(b%nat),mag(b%nsh)
   real(wp) :: qa0,am,ap,fac,dfac,ddfac,eta,deta,r,dr,gamma,dgamma,tau,dtau,x,dxr
   real(wp) :: v(3),dv(3),rv,alpha,dalpha,ker,dker,ze(b%nat),dze(b%nat),k(4),dk(4),powers(4)
   real(wp) :: d(3),dd(3),rr(6),drr(6),qr(3),dqr(3),rd,drd,rqr,drqr,r2,dr2
   real(wp) :: t1(3),t2(3),t3(6),dt3(6),s,ds,ebase(7)
   integer :: n,h,l,i,j,a,c,ksh,u0,v0,ao1,ao2,ash1,ash2
   logical :: failed
   n=size(z); h=b%nsh; l=b%nao
   df=0.0_wp
   if (n<1.or.b%nat/=n.or.any(shape(xyz)/=[3,n]).or.any(shape(dx)/=[3,n]) &
      & .or.any(shape(scale)/=[n,4]).or.any(shape(dscale)/=[n,4]).or.any(shape(p)/=[l,l]) &
      & .or.any(shape(m)/=[l,l]).or.any(shape(df)/=[l,l,7]).or..not.allocated(ints%s) &
      & .or..not.allocated(ints%dipole).or..not.allocated(ints%quadrupole) &
      & .or..not.allocated(dints%s).or..not.allocated(dints%dipole).or..not.allocated(dints%quadrupole)) then
      call env%error('Invalid electrostatic tangent inputs','electrostatic_tangent')
      return
   end if
   if (any(shape(ints%s)/=[l,l]).or.any(shape(dints%s)/=[l,l]) &
      & .or.any(shape(ints%dipole)/=[l,l,3]).or.any(shape(dints%dipole)/=[l,l,3]) &
      & .or.any(shape(ints%quadrupole)/=[l,l,6]).or.any(shape(dints%quadrupole)/=[l,l,6])) then
      call env%error('Inconsistent tangent moment-integral dimensions','electrostatic_tangent')
      return
   end if
   if (.not.all(ieee_is_finite(xyz)).or..not.all(ieee_is_finite(dx)) &
      & .or..not.all(ieee_is_finite(scale)).or..not.all(ieee_is_finite(dscale)) &
      & .or..not.all(ieee_is_finite(p)).or..not.all(ieee_is_finite(m)) &
      & .or..not.all(ieee_is_finite(ints%s)).or..not.all(ieee_is_finite(ints%dipole)) &
      & .or..not.all(ieee_is_finite(ints%quadrupole)).or..not.all(ieee_is_finite(dints%s)) &
      & .or..not.all(ieee_is_finite(dints%dipole)).or..not.all(ieee_is_finite(dints%quadrupole))) then
      call env%error('Nonfinite electrostatic tangent input','electrostatic_tangent')
      return
   end if
   allocate(qs(h),qa(n),dqs(h),dqa(n),dq(h),dmqsh(h),dip(3,n),ddip(3,n),quad(6,n),dquad(6,n))
   allocate(vs(h,7),dvs(h,7),va(n,2),dva(n,2),vd(3,n),dvd(3,n),vq(6,n),dvq(6,n))
   qs=0; qa=0; dq=0; dqs=0; dqa=0; dmqsh=0; mag=0; dip=0; ddip=0; quad=0; dquad=0
   do i=1,h
      a=b%shell_atom(i); ksh=i-b%first_shell(a)+1
      qs(i)=ref_occ(ksh,z(a))
      do u0=b%first_ao(i),b%first_ao(i+1)-1
         do v0=1,l
            qs(i)=qs(i)-p(u0,v0)*ints%s(u0,v0)
            dq(i)=dq(i)-p(u0,v0)*dints%s(u0,v0)
            dmqsh(i)=dmqsh(i)+m(u0,v0)*dints%s(u0,v0)
            mag(i)=mag(i)+m(u0,v0)*ints%s(u0,v0)
            dip(:,a)=dip(:,a)-p(u0,v0)*ints%dipole(u0,v0,:)
            ddip(:,a)=ddip(:,a)-p(u0,v0)*dints%dipole(u0,v0,:)
            quad(:,a)=quad(:,a)-p(u0,v0)*ints%quadrupole(u0,v0,:)
            dquad(:,a)=dquad(:,a)-p(u0,v0)*dints%quadrupole(u0,v0,:)
         end do
      end do
      qa(a)=qa(a)+qs(i); dqa(a)=dqa(a)+dq(i)
   end do
   dqs=dq
   vs=0; dvs=0; mq=0; dmq=0
   do i=1,h
      a=b%shell_atom(i); ksh=i-b%first_shell(a)+1
      mu(i)=ipea(ksh,z(a))*scale(a,2); dmu(i)=ipea(ksh,z(a))*dscale(a,2)
      u(i)=shell_hubbard(ksh,z(a))*hubbard(z(a))*scale(a,3)
      du(i)=shell_hubbard(ksh,z(a))*hubbard(z(a))*dscale(a,3)
      g3(i)=hubbard_deriv(z(a))*pg_tb3_kshell(b%scf(i)%l+1)
      g4(i)=0.036_wp*pg_tb4_kshell(b%scf(i)%l+1)
      mq(a)=mq(a)+mu(i)*qs(i); dmq(a)=dmq(a)+dmu(i)*qs(i)+mu(i)*dq(i)
   end do
   do i=1,h
      a=b%shell_atom(i); am=qa(a)-0.666666666_wp; ap=qa(a)+0.666666666_wp
      fac=1+0.0125_wp*(erf(am)+erf(ap))
      dfac=0.025_wp*(exp(-am*am)+exp(-ap*ap))/sqrt(pi)
      ddfac=-0.05_wp*(am*exp(-am*am)+ap*exp(-ap*ap))/sqrt(pi)*dqa(a)
      dvs(i,1)=dmu(i)*fac+mu(i)*dfac*dqa(a)+dmq(a)*dfac+mq(a)*ddfac
      vs(i,1)=mu(i)*fac+mq(a)*dfac
      do j=1,h
         c=b%shell_atom(j)
         eta=2/(1/u(i)+1/u(j))
         deta=0.5_wp*eta**2*(du(i)/u(i)**2+du(j)/u(j)**2)
         v=xyz(:,a)-xyz(:,c); dv=dx(:,a)-dx(:,c); r=norm2(v)
         dr=0; if(r>0) dr=dot_product(v,dv)/r
         gamma=1/(r+exp(-0.294621155_wp*r)/eta)
         dgamma=-gamma**2*(dr*(1-0.294621155_wp*exp(-0.294621155_wp*r)/eta) &
            & -exp(-0.294621155_wp*r)*deta/eta**2)
         vs(i,2)=vs(i,2)+gamma*qs(j)
         dvs(i,2)=dvs(i,2)+dgamma*qs(j)+gamma*dq(j)
         if(a/=c) then
            qa0=ref_occ(j-b%first_shell(c)+1,z(c))-zeff_shell(j-b%first_shell(c)+1,z(c))
            vs(i,2)=vs(i,2)+gamma*qa0
            dvs(i,2)=dvs(i,2)+dgamma*qa0
         end if
         if(a==c) then
            tau=-0.2093327496_wp*eta**2; dtau=-2*0.2093327496_wp*eta*deta
            dvs(i,7)=dvs(i,7)+wll_scale(z(a))*spin_w0(spin_index(b%scf(i)%l+1,b%scf(j)%l+1),z(a))*dmqsh(j)
         else
            x=r/eta; dxr=dr/eta-r*deta/eta**2
            tau=2.3_wp*x*(1-0.65_wp*x)*exp(-1.3_wp*x)
            dtau=2.3_wp*exp(-1.3_wp*x)*(1-2.6_wp*x+0.845_wp*x*x)*dxr
         end if
         dvs(i,3)=dvs(i,3)+g3(j)*(2*qs(j)*dq(j)*tau+qs(j)**2*dtau)/3 &
            & +2*g3(i)*(dq(i)*qs(j)*tau+qs(i)*dq(j)*tau+qs(i)*qs(j)*dtau)/3
         vs(i,3)=vs(i,3)+g3(j)*qs(j)**2*tau/3+2*g3(i)*qs(i)*qs(j)*tau/3
      end do
      dvs(i,4)=g4(i)*qs(i)**2*dq(i)/2
      vs(i,4)=g4(i)*qs(i)**3/6
      do j=1,h
         if(b%shell_atom(j)==a) then
            vs(i,7)=vs(i,7)+wll_scale(z(a))*spin_w0(spin_index(b%scf(i)%l+1,b%scf(j)%l+1),z(a))*mag(j)
         end if
      end do
   end do
   ! Atomic repulsion and anisotropic electrostatics, including moving centers,
   ! changing charges/moments, CN scales, and the final dipole scale factor.
   ze=rep_zeff(z)*(1-rep_q(z)*qa); dze=-rep_zeff(z)*rep_q(z)*dqa
   ebase=0.0_wp
   call atomic_pairs(env,z,xyz,scale,qa,dip,quad,ebase,va,vd,vq)
   call env%check(failed)
   if(failed) return
   do i=1,h
      a=b%shell_atom(i); vs(i,5:6)=va(a,:)
   end do
   call atomic_tangent()
   do i=1,h
      a=b%shell_atom(i); dvs(i,5:6)=dva(a,:)
   end do
   if (present(potential)) then
      potential%vsh=sum(dvs(:,:6),dim=2)
      potential%spin=dvs(:,7)
      potential%vd=dvd
      potential%vq=dvq
   end if
   do u0=1,l
      ash1=b%ao_shell(u0); ao1=b%shell_atom(ash1)
      do v0=1,u0
         ash2=b%ao_shell(v0); ao2=b%shell_atom(ash2)
         s=0.5_wp*ints%s(u0,v0); ds=0.5_wp*dints%s(u0,v0)
         df(u0,v0,:6)=-ds*(vs(ash1,:6)+vs(ash2,:6))-s*(dvs(ash1,:6)+dvs(ash2,:6))
         df(u0,v0,7)=ds*(vs(ash1,7)+vs(ash2,7))+s*(dvs(ash1,7)+dvs(ash2,7))
         df(u0,v0,6)=df(u0,v0,6)-0.5_wp*(dot_product(dvd(:,ao1),ints%dipole(u0,v0,:)) &
            & +dot_product(vd(:,ao1),dints%dipole(u0,v0,:))+dot_product(dvd(:,ao2),ints%dipole(v0,u0,:)) &
            & +dot_product(vd(:,ao2),dints%dipole(v0,u0,:))+dot_product(dvq(:,ao1),ints%quadrupole(u0,v0,:)) &
            & +dot_product(vq(:,ao1),dints%quadrupole(u0,v0,:))+dot_product(dvq(:,ao2),ints%quadrupole(v0,u0,:)) &
            & +dot_product(vq(:,ao2),dints%quadrupole(v0,u0,:)))
         df(v0,u0,:)=df(u0,v0,:)
      end do
   end do
contains
   subroutine atomic_tangent()
      integer :: ii,jj
      real(wp) :: aa,daa,rrr,drrr,kk, dkk, zprod,dzprod
      va=0; dva=0; vd=0; dvd=0; vq=0; dvq=0
      powers=[3._wp,5._wp,7._wp,9._wp]
      do ii=1,n
         do jj=1,n
            if(ii==jj) cycle
            v=xyz(:,jj)-xyz(:,ii); dv=dx(:,jj)-dx(:,ii)
            r=norm2(v); dr=dot_product(v,dv)/r; r2=r*r; dr2=2*r*dr
            rv=pair_radius(z(ii),z(jj))
            aa=scale(ii,1)*scale(jj,1)/(scale(ii,1)+scale(jj,1))
            daa=(scale(jj,1)**2*dscale(ii,1)+scale(ii,1)**2*dscale(jj,1))/(scale(ii,1)+scale(jj,1))**2
            call rep_derivative(z(ii),z(jj),r,rv,aa,rrr,drrr)
            kk=rep_kernel(z(ii),z(jj),r,rv,aa)
            dkk=rrr*dr+drrr*daa
            zprod=ze(jj); dzprod=dze(jj)
            dva(ii,1)=dva(ii,1)-rep_q(z(ii))*rep_zeff(z(ii))*(dzprod*kk+zprod*dkk)
            do ksh=1,4
               k(ksh)=0.5_wp*coeff(ksh)*(1+erf(slope(ksh)*(r-rv)))/r**powers(ksh)
               dk(ksh)=coeff(ksh)*slope(ksh)*exp(-(slope(ksh)*(r-rv))**2)/sqrt(pi)/r**powers(ksh)-k(ksh)*powers(ksh)/r
               dk(ksh)=dk(ksh)*dr
            end do
            d=dip(:,jj)*scale(jj,4); dd=ddip(:,jj)*scale(jj,4)+dip(:,jj)*dscale(jj,4)
            rd=dot_product(v,d); drd=dot_product(dv,d)+dot_product(v,dd)
            rr=sym(v,v); drr=2*sym(v,dv)
            qr=matmul(reshape(quad([1,2,4,2,3,5,4,5,6],jj),[3,3]),v)
            dqr=matmul(reshape(dquad([1,2,4,2,3,5,4,5,6],jj),[3,3]),v) &
               & +matmul(reshape(quad([1,2,4,2,3,5,4,5,6],jj),[3,3]),dv)
            rqr=dot_product(v,qr); drqr=dot_product(dv,qr)+dot_product(v,dqr)
            va(ii,2)=va(ii,2)-rd*k(1)+rqr*k(2)
            dva(ii,2)=dva(ii,2)-drd*k(1)-rd*dk(1)+drqr*k(2)+rqr*dk(2)
            vd(:,ii)=vd(:,ii)+qa(jj)*v*k(1)+(d*r2-3*v*rd)*k(2)+(5*v*rqr-2*r2*qr)*k(3)
            dvd(:,ii)=dvd(:,ii)+dqa(jj)*v*k(1)+qa(jj)*(dv*k(1)+v*dk(1)) &
               & +(dd*r2+d*dr2-3*dv*rd-3*v*drd)*k(2)+(d*r2-3*v*rd)*dk(2) &
               & +(5*dv*rqr+5*v*drqr-2*dr2*qr-2*r2*dqr)*k(3)+(5*v*rqr-2*r2*qr)*dk(3)
            vq(:,ii)=vq(:,ii)+qa(jj)*rr*k(2)-(5*rr*rd-2*r2*sym(v,d))*k(3) &
               & +(35*rr*rqr-20*r2*sym(v,qr)+3*r2*r2*[1,2,1,2,2,1]*quad(:,jj))*k(4)/3
            t3=sym(v,d); dt3=sym(dv,d)+sym(v,dd)
            dvdummy: block
               real(wp) :: term(6),dterm(6)
               term=5*rr*rd-2*r2*t3
               dterm=5*drr*rd+5*rr*drd-2*dr2*t3-2*r2*dt3
               dvq(:,ii)=dvq(:,ii)+dqa(jj)*rr*k(2)+qa(jj)*(drr*k(2)+rr*dk(2)) &
                  & -dterm*k(3)-term*dk(3)
               term=35*rr*rqr-20*r2*sym(v,qr)+3*r2*r2*[1,2,1,2,2,1]*quad(:,jj)
               dterm=35*drr*rqr+35*rr*drqr-20*dr2*sym(v,qr)-20*r2*(sym(dv,qr)+sym(v,dqr)) &
                  & +6*r2*dr2*[1,2,1,2,2,1]*quad(:,jj)+3*r2*r2*[1,2,1,2,2,1]*dquad(:,jj)
               dvq(:,ii)=dvq(:,ii)+dterm*k(4)/3+term*dk(4)/3
            end block dvdummy
         end do
      end do
      do ii=1,n
         dvd(:,ii)=dvd(:,ii)*scale(ii,4)+vd(:,ii)*dscale(ii,4)
         vd(:,ii)=vd(:,ii)*scale(ii,4)
      end do
   end subroutine
end subroutine electrostatic_tangent


subroutine isotropic(z,xyz,scale,b,q,qa,mag,e,vs)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),scale(:,:),q(:),qa(:),mag(:)
   type(gxtb_basis), intent(in) :: b
   real(wp), intent(inout) :: e(:),vs(:,:)
   real(wp) :: mu(b%nsh),u(b%nsh),rr(b%nsh),g3(b%nsh),g4(b%nsh),mq(b%nat)
   real(wp) :: am,ap,fac,df,r,eta,gamma,tau,x,tq,w
   integer :: i,j,a,c,k,l
   mq=0.0_wp
   do i=1,b%nsh
      a=b%shell_atom(i)
      k=i-b%first_shell(a)+1
      l=b%scf(i)%l+1
      mu(i)=ipea(k,z(a))*scale(a,2)
      u(i)=shell_hubbard(k,z(a))*hubbard(z(a))*scale(a,3)
      rr(i)=ref_occ(k,z(a))-zeff_shell(k,z(a))
      g3(i)=hubbard_deriv(z(a))*pg_tb3_kshell(l)
      g4(i)=0.036_wp*pg_tb4_kshell(l)
      mq(a)=mq(a)+mu(i)*q(i)
   end do
   do i=1,b%nsh
      a=b%shell_atom(i)
      am=qa(a)-0.666666666_wp
      ap=qa(a)+0.666666666_wp
      fac=1.0_wp+0.0125_wp*(erf(am)+erf(ap))
      df=0.025_wp*(exp(-am*am)+exp(-ap*ap))/sqrt(pi)
      e(1)=e(1)+q(i)*mu(i)*fac
      vs(i,1)=mu(i)*fac+mq(a)*df
      tq=0.0_wp
      do j=1,b%nsh
         c=b%shell_atom(j)
         eta=2.0_wp/(1.0_wp/u(i)+1.0_wp/u(j))
         r=norm2(xyz(:,a)-xyz(:,c))
         gamma=1.0_wp/(r+exp(-0.294621155_wp*r)/eta)
         e(2)=e(2)+0.5_wp*q(i)*gamma*q(j)
         vs(i,2)=vs(i,2)+gamma*q(j)
         if (a==c) then
            tau=-0.2093327496_wp*eta**2
            w=wll_scale(z(a))*spin_w0(spin_index(b%scf(i)%l+1,b%scf(j)%l+1),z(a))
            vs(i,7)=vs(i,7)+w*mag(j)
         else
            e(2)=e(2)+q(i)*gamma*rr(j)
            vs(i,2)=vs(i,2)+gamma*rr(j)
            x=r/eta
            tau=2.3_wp*x*(1.0_wp-0.65_wp*x)*exp(-1.3_wp*x)
         end if
         tq=tq+tau*q(j)
         vs(i,3)=vs(i,3)+g3(j)*q(j)**2*tau/3
      end do
      e(3)=e(3)+g3(i)*q(i)**2*tq/3
      vs(i,3)=vs(i,3)+2*g3(i)*q(i)*tq/3
      e(4)=e(4)+g4(i)*q(i)**4/24
      vs(i,4)=g4(i)*q(i)**3/6
      e(7)=e(7)+0.5_wp*mag(i)*vs(i,7)
   end do
end subroutine

pure real(wp) function rep_kernel(a,b,r,rv,alpha) result(kernel)
   integer, intent(in) :: a,b
   real(wp), intent(in) :: r,rv,alpha
   real(wp) :: t,x,kp
   kernel=0.0_wp
   if (r>25.0_wp.or.r<1.e-6_wp) return
   t=rv/r
   x=r+sqrt(rep_roffset(a)*rep_roffset(b))
   kp=0.5_wp*(merge(light,heavy,a<=2)+merge(light,heavy,b<=2))
   kernel=(0.0046511298_wp*exp(-0.73_wp*alpha*x*x)+exp(-alpha*x*sqrt(x))) &
      & *(1.0_wp+0.5_wp*(rep_k1(a)+rep_k1(b))/r+kp*t*t+0.011095539524126988_wp*t**3+0.011607795128002491_wp*t**4)
end function

pure function sym(a,b) result(v)
   real(wp), intent(in) :: a(3),b(3)
   real(wp) :: v(6)
   v=[a(1)*b(1),a(1)*b(2)+a(2)*b(1),a(2)*b(2),a(1)*b(3)+a(3)*b(1),a(2)*b(3)+a(3)*b(2),a(3)*b(3)]
end function

subroutine atomic_pairs(env,z,xyz,scale,q,dip,quad,e,va,vd,vq,state,variation)
   type(moment_state), optional, intent(inout) :: state
   logical, optional, intent(in) :: variation
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),scale(:,:),q(:),dip(:,:),quad(:,:)
   real(wp), intent(inout) :: e(:)
   real(wp), intent(out) :: va(:,:),vd(:,:),vq(:,:)
   real(wp) :: ze(size(z)),r,rv,alpha,ker,k(4),v(3),r2,rr(6),d(3),qr(3),rd,rqr
   integer :: i,j
   ze=rep_zeff(z)*(1.0_wp-rep_q(z)*q)
   if (present(variation)) then
      if (variation) ze=-rep_zeff(z)*rep_q(z)*q
   end if
   va=0.0_wp
   vd=0.0_wp
   vq=0.0_wp
   if (present(state)) allocate(state%dscale(size(z)))
   ! Directed rows make the dipole and quadrupole potentials local to i.
   do i=1,size(z)
      do j=1,size(z)
         if (i==j) cycle
         v=xyz(:,j)-xyz(:,i)
         r2=dot_product(v,v)
         r=sqrt(r2)
         if (r<=sqrt(epsilon(r))) then
            call env%error('Coincident AES centers','electrostatic_terms')
            return
         end if
         rv=pair_radius(z(i),z(j))
         alpha=scale(i,1)*scale(j,1)/(scale(i,1)+scale(j,1))
         ker=rep_kernel(z(i),z(j),r,rv,alpha)
         if (j<i) e(5)=e(5)+ze(i)*ze(j)*ker
         va(i,1)=va(i,1)-rep_q(z(i))*rep_zeff(z(i))*ze(j)*ker
         k=0.5_wp*coeff*(1.0_wp+erf(slope*(r-rv)))/r**[3,5,7,9]
         d=dip(:,j)*scale(j,4)
         rd=dot_product(v,d)
         rr=sym(v,v)
         qr=matmul(reshape(quad([1,2,4,2,3,5,4,5,6],j),[3,3]),v)
         rqr=dot_product(v,qr)
         va(i,2)=va(i,2)-rd*k(1)+rqr*k(2)
         vd(:,i)=vd(:,i)+q(j)*v*k(1)+(d*r2-3*v*rd)*k(2)+(5*v*rqr-2*r2*qr)*k(3)
         vq(:,i)=vq(:,i)+q(j)*rr*k(2)-(5*rr*rd-2*r2*sym(v,d))*k(3) &
            & +(35*rr*rqr-20*r2*sym(v,qr)+3*r2*r2*[1,2,1,2,2,1]*quad(:,j))*k(4)/3
      end do
      if (present(state)) state%dscale(i)=dot_product(vd(:,i),dip(:,i))
      vd(:,i)=vd(:,i)*scale(i,4)
   end do
   e(6)=0.5_wp*(dot_product(q,va(:,2))+sum(dip*vd)+sum(quad*vq))
end subroutine

!> Accumulate explicit derivatives at fixed Mulliken moments. grad is in
!> Eh/bohr and wc in Eh per main-model CN. The latter includes scale response.
subroutine electrostatic_gradient(z,xyz,scale,dscale,b,st,grad,wc)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),scale(:,:),dscale(:,:)
   type(gxtb_basis), intent(in) :: b
   type(moment_state), intent(in) :: st
   real(wp), intent(inout) :: grad(:,:),wc(:)
   real(wp) :: u(b%nsh),du(b%nsh),rr(b%nsh),g3(b%nsh),ze(b%nat)
   real(wp) :: r,eta,ex,gamma,x,tau,dt,dr,dh,fac,w2,w3,v(3),dv(3),al,rv,da,den
   integer :: i,j,a,c,k
   associate(q=>st%q,qa=>st%qa)
   do i=1,b%nsh
      a=b%shell_atom(i)
      k=i-b%first_shell(a)+1
      fac=1+0.0125_wp*(erf(qa(a)-0.666666666_wp)+erf(qa(a)+0.666666666_wp))
      wc(a)=wc(a)+ipea(k,z(a))*dscale(a,2)*fac*q(i)
      u(i)=shell_hubbard(k,z(a))*hubbard(z(a))*scale(a,3)
      du(i)=shell_hubbard(k,z(a))*hubbard(z(a))*dscale(a,3)
      rr(i)=ref_occ(k,z(a))-zeff_shell(k,z(a))
      g3(i)=hubbard_deriv(z(a))*pg_tb3_kshell(b%scf(i)%l+1)*q(i)**2/3
   end do
   do i=1,b%nsh
      a=b%shell_atom(i)
      do j=1,i
         c=b%shell_atom(j)
         eta=2/(1/u(i)+1/u(j))
         w2=q(i)*q(j)
         w3=g3(i)*q(j)+g3(j)*q(i)
         if (i==j) then
            w2=w2/2
            w3=w3/2
         end if
         if (a==c) then
            dh=w2-w3*2*0.2093327496_wp*eta
         else
            w2=w2+q(i)*rr(j)+q(j)*rr(i)
            v=xyz(:,a)-xyz(:,c)
            r=norm2(v)
            ex=exp(-0.294621155_wp*r)
            gamma=1/(r+ex/eta)
            x=r/eta
            tau=1.3_wp*x
            dt=2.3_wp*exp(-tau)*(1-2*tau+0.5_wp*tau**2)
            dr=-w2*gamma**2*(1-0.294621155_wp*ex/eta)+w3*dt/eta
            dh=(w2*ex*gamma**2-w3*dt*r)/eta**2
            grad(:,a)=grad(:,a)+dr*v/r
            grad(:,c)=grad(:,c)-dr*v/r
         end if
         wc(a)=wc(a)+dh*0.5_wp*(eta/u(i))**2*du(i)
         wc(c)=wc(c)+dh*0.5_wp*(eta/u(j))**2*du(j)
      end do
   end do
   ze=rep_zeff(z)*(1-rep_q(z)*qa)
   wc=wc+st%dscale*dscale(:,4)
   do i=1,b%nat
      do j=1,i-1
         v=xyz(:,j)-xyz(:,i)
         r=norm2(v)
         rv=pair_radius(z(i),z(j))
         den=scale(i,1)+scale(j,1)
         al=scale(i,1)*scale(j,1)/den
         call rep_derivative(z(i),z(j),r,rv,al,dr,da)
         da=da*ze(i)*ze(j)
         wc(i)=wc(i)+da*(scale(j,1)/den)**2*dscale(i,1)
         wc(j)=wc(j)+da*(scale(i,1)/den)**2*dscale(j,1)
         call aes_derivative(v,r,rv,qa(i),qa(j),st%dip(:,i)*scale(i,4),st%dip(:,j)*scale(j,4), &
            & st%quad(:,i),st%quad(:,j),dv)
         dv=dv+ze(i)*ze(j)*dr*v/r
         grad(:,j)=grad(:,j)+dv
         grad(:,i)=grad(:,i)-dv
      end do
   end do
   end associate
end subroutine

pure subroutine rep_derivative(a,b,r,rv,al,dr,da)
   integer, intent(in) :: a,b
   real(wp), intent(in) :: r,rv,al
   real(wp), intent(out) :: dr,da
   real(wp) :: x,t,ga,gb,poly,terms(4)
   dr=0.0_wp
   da=0.0_wp
   if (r>25.0_wp.or.r<1.e-6_wp) return
   x=r+sqrt(rep_roffset(a)*rep_roffset(b))
   t=rv/r
   ga=0.0046511298_wp*exp(-0.73_wp*al*x*x)
   gb=exp(-al*x*sqrt(x))
   terms=[0.5_wp*(rep_k1(a)+rep_k1(b))/r,0.5_wp*(merge(light,heavy,a<=2)+merge(light,heavy,b<=2))*t*t, &
      & 0.011095539524126988_wp*t**3,0.011607795128002491_wp*t**4]
   poly=1+sum(terms)
   dr=-al*(1.46_wp*x*ga+1.5_wp*sqrt(x)*gb)*poly-(ga+gb)*sum([1,2,3,4]*terms)/r
   da=-(0.73_wp*x*x*ga+x*sqrt(x)*gb)*poly
end subroutine

! Differentiate the four multipole contractions before radial damping.
pure subroutine aes_derivative(v,r,rv,qi,qj,di,dj,ai,aj,dv)
   real(wp), intent(in) :: v(3),r,rv,qi,qj,di(3),dj(3),ai(6),aj(6)
   real(wp), intent(out) :: dv(3)
   integer, parameter :: powers(*)=[3,5,7,9],idx(*)=[1,2,4,2,3,5,4,5,6]
   real(wp) :: ti(3,3),tj(3,3),vi(3),vj(3),ri,rj,si,sj,dd,qq,qd,vv,r2,k(4),dk(4),e(4),d(3,4)
   ti=reshape(ai(idx),[3,3]); tj=reshape(aj(idx),[3,3])
   vi=matmul(ti,v); vj=matmul(tj,v)
   ri=dot_product(v,di); rj=dot_product(v,dj)
   si=dot_product(v,vi); sj=dot_product(v,vj)
   dd=dot_product(di,dj); qq=sum(ti*tj)
   qd=dot_product(di,vj)-dot_product(dj,vi)
   vv=dot_product(vi,vj)
   r2=r*r
   e(1)=qj*ri-qi*rj
   e(2)=qj*si+qi*sj+dd*r2-3*ri*rj
   e(3)=5*(ri*sj-rj*si)-2*r2*qd
   e(4)=(35*si*sj-20*r2*vv)/3+qq*r2**2
   d(:,1)=qj*di-qi*dj
   d(:,2)=2*(qj*vi+qi*vj+dd*v)-3*(ri*dj+rj*di)
   d(:,3)=5*(di*sj-dj*si+2*(ri*vj-rj*vi))-4*v*qd-2*r2*(matmul(tj,di)-matmul(ti,dj))
   d(:,4)=(70*(vi*sj+vj*si)-40*v*vv-20*r2*(matmul(ti,vj)+matmul(tj,vi)))/3+4*qq*r2*v
   k=0.5_wp*coeff*(1+erf(slope*(r-rv)))/r**powers
   dk=coeff*slope*exp(-(slope*(r-rv))**2)/sqrt(pi)/r**powers-k*powers/r
   dv=matmul(d,k)+v*dot_product(e,dk)/r
end subroutine
!> Local electrostatic curvature at fixed Mulliken variables (Eh for bohr
!> directions). Four-point derivative of explicit pair forces, as in axtb
!> 296b286 analytic.rs. Scale derivatives are independent inputs: the last
!> term differentiates the scale Jacobian, not the Mulliken variables.
subroutine fixed_moment_mixed(env,z,xyz,b,st,scale,dx,dy,sx,sy,sxy,value)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   type(gxtb_basis), intent(in) :: b
   type(moment_state), intent(in) :: st
   real(wp), intent(in) :: xyz(:,:),scale(:,:),dx(:,:),dy(:,:),sx(:,:),sy(:,:),sxy(:,:)
   real(wp), intent(out) :: value
   real(wp), parameter :: offsets(4)=[-2._wp,-1._wp,1._wp,2._wp]
   real(wp) :: h,t,pos(3,b%nat),sc(b%nat,4),grad(3,b%nat),wc(b%nat),sample(4)
   real(wp) :: va(b%nat,2),vd(3,b%nat),vq(6,b%nat),e(7)
   type(moment_state) :: local
   integer :: i
   logical :: failed
   h=2.e-4_wp/max(1._wp,maxval(abs(dy)))
   local=st
   do i=1,4
      t=h*offsets(i); pos=xyz+t*dy; sc=scale+t*sy
      deallocate(local%dscale)
      e=0._wp
      call atomic_pairs(env,z,pos,sc,st%qa,st%dip,st%quad,e,va,vd,vq,local)
      call env%check(failed)
      if (failed) return
      grad=0._wp; wc=0._wp
      call electrostatic_gradient(z,pos,sc,sx+t*sxy,b,local,grad,wc)
      sample(i)=sum(grad*dx)+sum(wc)
   end do
   value=(8*(sample(3)-sample(2))-(sample(4)-sample(1)))/(12*h)
end subroutine
end module xtb_gxtb_electrostatics
