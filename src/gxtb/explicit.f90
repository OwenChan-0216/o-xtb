! SPDX-License-Identifier: LGPL-3.0-or-later
!> Mixed nuclear derivatives of the g-xTB 2.0.1 Lagrangian. Decomposition
!> adapted from axtb 296b286, crates/gxtb/src/{analytic,explicit}.rs.
!> No SCF or CPKS solves here. Directions are Cartesian, in bohr.
module xtb_gxtb_explicit
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_constants, only : pi
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_v201, only : h0_dip_scale
   use xtb_gxtb_geometry, only : gxtb_geometry,prepare_gxtb_geometry,geometry_tangent,geometry_mixed
   use xtb_gxtb_basis, only : gxtb_basis,build_gxtb_basis
   use xtb_gxtb_matrices, only : gxtb_moments,build_gxtb_moments,moments_tangent,moments_mixed, &
      & moment_stencil_cache
   use xtb_gxtb_electrostatics, only : moment_state,electrostatic_terms,electrostatic_tangent, &
      & fixed_moment_mixed,pair_radius
   use xtb_gxtb_h0, only : h0_mixed,h0_stencil_cache
   use xtb_gxtb_exchange, only : exchange_mixed
   use xtb_gxtb_revd4, only : dispersion_mixed
   use xtb_gxtb_profile, only : profile_context,profile_scope,profile_start,profile_stop
   implicit none
   private
   public :: explicit_mixed,response_cross,explicit_workspace

   !> Integral data at the four local stencil nodes for a single y direction.
   !> No density, response or contracted curvature is shared between calls.
   type :: explicit_workspace
      private
      type(moment_stencil_cache) :: moments
      type(h0_stencil_cache) :: h0
   end type
contains

!> Electronic cross contribution in Eh: Tr(F^x P^y) - Tr(S^x W^y).
!> parts are the 16 fixed-density perturbations, W has positive sign.
subroutine response_cross(env,parts,sx,dp,dw,value)
   type(TEnvironment), intent(inout) :: env
   real(wp), intent(in) :: parts(:,:,:),sx(:,:),dp(:,:,:),dw(:,:,:)
   real(wp), intent(out) :: value
   real(wp), allocatable :: f(:,:)
   integer :: n,ns
   value=0._wp
   n=size(sx,1); ns=size(dp,3)
   if (n<1.or.size(sx,2)/=n.or.any(shape(parts)/=[n,n,16]).or.ns<1.or.ns>2.or. &
      & any(shape(dp)/=[n,n,ns]).or.any(shape(dw)/=shape(dp)).or..not.all(ieee_is_finite(parts)).or. &
      & .not.all(ieee_is_finite(sx)).or..not.all(ieee_is_finite(dp)).or..not.all(ieee_is_finite(dw))) then
      call env%error('Invalid response contraction','response_cross'); return
   end if
   f=sum(parts(:,:,:6),dim=3)+sum(parts(:,:,8:14),dim=3)
   value=sum(f*sum(dp,dim=3))-sum(sx*sum(dw,dim=3))
   if (ns==2) value=value+sum((parts(:,:,7)+parts(:,:,15)+parts(:,:,16))*(dp(:,:,1)-dp(:,:,2)))
end subroutine

!> Fixed-P,W mixed derivative (Eh/bohr**2 for Cartesian unit vectors).
!> Order: electrostatics, dipole anisotropy, H0, ACP, exchange, bond order,
!> revD4 including ATM, negative energy-weighted overlap (Pulay).
subroutine explicit_mixed(env,z,xyz,charge,density,weighted,dx,dy,terms,profile,cache)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge,density(:,:,:),weighted(:,:,:),dx(:,:),dy(:,:)
   real(wp), intent(out) :: terms(8)
   type(profile_context), optional, target, intent(inout) :: profile
   type(explicit_workspace), optional, intent(inout) :: cache
   type(profile_scope) :: scope,scope_total,moments
   type(gxtb_geometry) :: g
   type(gxtb_basis) :: b
   type(gxtb_moments) :: base,x,y,xy,zero
   type(moment_state) :: st,bx,by,bxy,vx,vy
   real(wp), allocatable :: p(:,:),m(:,:),f(:,:,:),qs(:),qa(:),dqs(:),dqa(:)
   real(wp) :: cx(size(z)),cy(size(z)),cxy(size(z)),ux(size(z)),uy(size(z)),uxy(size(z))
   real(wp) :: qx(size(z)),qy(size(z)),qxy(size(z)),ax(size(z),4),ay(size(z),4),axy(size(z),4)
   real(wp) :: e(7),v(8)
   integer :: n,ns,i
   logical :: failed
   call profile_start(profile,scope_total,'explicit.total')
   terms=0._wp
   ns=size(density,3)
   if (any(shape(dx)/=[3,size(z)]).or.any(shape(dy)/=shape(dx)).or.ns<1.or.ns>2.or. &
      & any(shape(density)/=shape(weighted)).or..not.all(ieee_is_finite(density)).or. &
      & .not.all(ieee_is_finite(weighted)).or..not.all(ieee_is_finite(dx)).or..not.all(ieee_is_finite(dy))) then
      call env%error('Invalid directions or spin densities','explicit_mixed'); return
   end if
   call profile_start(profile,scope,'explicit.shared_setup')
   call prepare_gxtb_geometry(env,z,xyz,charge,g)
   call env%check(failed); if (failed) return
   call build_gxtb_basis(env,z,g%q,g%basis_cn,b)
   call env%check(failed); if (failed) return
   n=b%nao
   if (any(shape(density)/=[n,n,ns])) then
      call env%error('Density dimensions do not match AO basis','explicit_mixed'); return
   end if
   do i=1,ns
      if (maxval(abs(density(:,:,i)-transpose(density(:,:,i))))>1.e-12_wp.or. &
         & maxval(abs(weighted(:,:,i)-transpose(weighted(:,:,i))))>1.e-10_wp) then
         call env%error('Asymmetric density or weighted density','explicit_mixed'); return
      end if
   end do
   p=sum(density,dim=3); allocate(m(n,n)); m=0._wp
   if (ns==2) m=density(:,:,1)-density(:,:,2)
   call geometry_tangent(env,g,dx,cx,ux,qx)
   call env%check(failed); if (failed) return
   call geometry_tangent(env,g,dy,cy,uy,qy)
   call env%check(failed); if (failed) return
   call geometry_mixed(env,g,dx,dy,cxy,uxy,qxy)
   call env%check(failed); if (failed) return
   ! All four scales are affine in sqrt(CN + 1e-12).
   ax=g%dscale*spread(cx,2,4); ay=g%dscale*spread(cy,2,4)
   axy=g%dscale*spread(cxy-0.5_wp*cx*cy/(g%cn+1.e-12_wp),2,4)
   call profile_start(profile,moments,'explicit.moments_base')
   call build_gxtb_moments(env,b,xyz,base)
   call profile_stop(moments)
   call env%check(failed); if (failed) return
   call profile_start(profile,moments,'explicit.moments_first')
   call moments_tangent(env,b,xyz,dx,b%q_scf%dq*qx+b%q_scf%dcn*ux,x)
   call env%check(failed); if (failed) return
   call moments_tangent(env,b,xyz,dy,b%q_scf%dq*qy+b%q_scf%dcn*uy,y)
   call env%check(failed); if (failed) return
   call profile_stop(moments)
   call profile_start(profile,moments,'explicit.moments_mixed')
   if (present(cache)) then
      call moments_mixed(env,z,xyz,g%q,g%basis_cn,dx,dy,qx,qy,qxy,ux,uy,uxy,xy,cache%moments)
   else
      call moments_mixed(env,z,xyz,g%q,g%basis_cn,dx,dy,qx,qy,qxy,ux,uy,uxy,xy)
   end if
   call profile_stop(moments)
   call env%check(failed); if (failed) return
   call profile_stop(scope)
   call profile_start(profile,scope,'explicit.electrostatics_group')
   call electrostatic_terms(env,z,xyz,g%scale,b,base,p,m,e,f,state=st)
   call env%check(failed); if (failed) return
   call populations(b,p,m,x,bx)
   call populations(b,p,m,y,by)
   call populations(b,p,m,xy,bxy)
   ! vy includes K*by; vx deliberately excludes K*bx to count bx.K.by once.
   zero=base; zero%s=0._wp; zero%dipole=0._wp; zero%quadrupole=0._wp
   call electrostatic_tangent(env,z,xyz,g%scale,b,base,p,m,dx,ax,zero,f,qs,qa,dqs,dqa,vx)
   call env%check(failed); if (failed) return
   call electrostatic_tangent(env,z,xyz,g%scale,b,base,p,m,dy,ay,y,f,qs,qa,dqs,dqa,vy)
   call env%check(failed); if (failed) return
   deallocate(f)
   call fixed_moment_mixed(env,z,xyz,b,st,g%scale,dx,dy,ax,ay,axy,v(1))
   call env%check(failed); if (failed) return
   v(1)=v(1)+contract(st,bxy)+contract(vx,by)+contract(vy,bx)
   call profile_stop(scope)
   call profile_start(profile,scope,'explicit.dipole_anisotropy')
   v(2)=anisotropy(z,xyz,dx,dy,st%dip,bx%dip,by%dip,bxy%dip)
   call profile_stop(scope)
   call profile_start(profile,scope,'explicit.h0_acp_group')
   if (present(cache)) then
      call h0_mixed(env,z,xyz,g%q,g%basis_cn,g%cn,p,dx,dy,qx,qy,qxy,ux,uy,uxy,cx,cy,cxy,v(3:4),cache%h0)
   else
      call h0_mixed(env,z,xyz,g%q,g%basis_cn,g%cn,p,dx,dy,qx,qy,qxy,ux,uy,uxy,cx,cy,cxy,v(3:4))
   end if
   call env%check(failed); if (failed) return
   call profile_stop(scope)
   call profile_start(profile,scope,'explicit.exchange_bond_order_group')
   call exchange_mixed(z,xyz,b,p,m,base%s,st%q,dx,dy,x%s,y%s,xy%s,bx%q,by%q,bxy%q,v(5:6))
   call profile_stop(scope)
   call profile_start(profile,scope,'explicit.revd4')
   call dispersion_mixed(z,xyz,st%qa,dx,dy,bx%qa,by%qa,bxy%qa,v(7))
   call profile_stop(scope)
   call profile_start(profile,scope,'explicit.pulay')
   v(8)=-sum(sum(weighted,dim=3)*xy%s)
   call profile_stop(scope)
   if (.not.all(ieee_is_finite(v))) then
      call env%error('Nonfinite mixed derivative','explicit_mixed'); return
   end if
   terms=v
   call profile_stop(scope_total)
end subroutine

! Mulliken variations at fixed density: no neutral population offset.
subroutine populations(b,p,m,t,r)
   type(gxtb_basis), intent(in) :: b
   real(wp), intent(in) :: p(:,:),m(:,:)
   type(gxtb_moments), intent(in) :: t
   type(moment_state), intent(out) :: r
   integer :: i,j,h,a
   allocate(r%q(b%nsh),r%spin(b%nsh),r%qa(b%nat),r%dip(3,b%nat),r%quad(6,b%nat))
   r%q=0._wp; r%qa=0._wp; r%spin=0._wp; r%dip=0._wp; r%quad=0._wp
   do i=1,b%nao
      h=b%ao_shell(i); a=b%shell_atom(h)
      do j=1,b%nao
         r%q(h)=r%q(h)-p(i,j)*t%s(i,j)
         r%spin(h)=r%spin(h)+m(i,j)*t%s(i,j)
         r%dip(:,a)=r%dip(:,a)-p(i,j)*t%dipole(i,j,:)
         r%quad(:,a)=r%quad(:,a)-p(i,j)*t%quadrupole(i,j,:)
      end do
   end do
   do h=1,b%nsh
      a=b%shell_atom(h); r%qa(a)=r%qa(a)+r%q(h)
   end do
end subroutine

pure real(wp) function contract(v,r)
   type(moment_state), intent(in) :: v,r
   contract=sum(v%vsh*r%q)+sum(v%spin*r%spin)+sum(v%vd*r%dip)+sum(v%vq*r%quad)
end function

pure real(wp) function anisotropy(z,xyz,dx,dy,d,dxm,dym,dxym) result(e)
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),dx(:,:),dy(:,:),d(:,:),dxm(:,:),dym(:,:),dxym(:,:)
   real(wp) :: v(3),x(3),y(3),r,rx,ry,rxy,u,f,fp,fxy,c
   integer :: i,j
   e=0._wp
   do i=1,size(z)
      do j=1,i-1
         v=xyz(:,j)-xyz(:,i); x=dx(:,j)-dx(:,i); y=dy(:,j)-dy(:,i)
         r=norm2(v); rx=dot_product(v,x)/r; ry=dot_product(v,y)/r
         rxy=(dot_product(x,y)-rx*ry)/r
         c=0.25_wp*(h0_dip_scale(z(i))+h0_dip_scale(z(j)))
         u=1.5_wp*(pair_radius(z(i),z(j))-r)
         f=c*(1+erf(u)); fp=-3*c*exp(-u*u)/sqrt(pi)
         fxy=fp*(rxy+3*u*rx*ry)
         e=e+dot_product(fxy*v+fp*(rx*y+ry*x),d(:,i)-d(:,j)) &
            & +dot_product(fp*rx*v+f*x,dym(:,i)-dym(:,j)) &
            & +dot_product(fp*ry*v+f*y,dxm(:,i)-dxm(:,j))+dot_product(f*v,dxym(:,i)-dxym(:,j))
      end do
   end do
end function
end module xtb_gxtb_explicit
