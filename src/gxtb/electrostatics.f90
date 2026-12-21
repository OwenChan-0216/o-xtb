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
subroutine electrostatic_terms(env,z,xyz,scale,b,ints,p,m,e,f,shell_charge,atom_charge,guess)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),scale(:,:),p(:,:),m(:,:)
   type(gxtb_basis), intent(in) :: b
   type(gxtb_moments), intent(in) :: ints
   real(wp), intent(out) :: e(7)
   real(wp), allocatable, optional, intent(out) :: shell_charge(:),atom_charge(:)
   real(wp), optional, intent(in) :: guess(:)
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
   call atomic_pairs(env,z,xyz,scale,qa,dip,quad,e,va,vd,vq)
   block
      logical :: failed
      call env%check(failed)
      if (failed) return
   end block
   do i=1,h
      a=b%shell_atom(i)
      vs(i,5:6)=va(a,:)
   end do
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
   real(wp), parameter :: light=0.012098131381864387_wp,heavy=0.008544252691968662_wp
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

subroutine atomic_pairs(env,z,xyz,scale,q,dip,quad,e,va,vd,vq)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),scale(:,:),q(:),dip(:,:),quad(:,:)
   real(wp), intent(inout) :: e(:)
   real(wp), intent(out) :: va(:,:),vd(:,:),vq(:,:)
   real(wp), parameter :: coeff(*)=[0.3405910191_wp,0.1691310614_wp,0.074034339_wp,-0.02_wp]
   real(wp), parameter :: slope(*)=[0.5_wp,1.0_wp,1.0_wp,1.0_wp]
   real(wp) :: ze(size(z)),r,rv,alpha,ker,k(4),v(3),r2,rr(6),d(3),qr(3),rd,rqr
   integer :: i,j
   ze=rep_zeff(z)*(1.0_wp-rep_q(z)*q)
   va=0.0_wp
   vd=0.0_wp
   vq=0.0_wp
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
      vd(:,i)=vd(:,i)*scale(i,4)
   end do
   e(6)=0.5_wp*(dot_product(q,va(:,2))+sum(dip*vd)+sum(quad*vq))
end subroutine
end module xtb_gxtb_electrostatics
