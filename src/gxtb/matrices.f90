! SPDX-License-Identifier: LGPL-3.0-or-later
!> Molecular AO moments for g-xTB 2.0.1 (Froitzheim et al., doi:10.26434/chemrxiv-2025-bjxvt).
!> Ordered-pair convention of axtb 296b286, gxtb/src/basis.rs.
module xtb_gxtb_matrices
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_basis, only : gxtb_basis, build_gxtb_basis
   use xtb_gxtb_integrals, only : gxtb_shell_pair
   implicit none
   private
   public :: gxtb_moments, build_gxtb_moments, moments_tangent, moments_mixed

   !> SCF overlap (dimensionless), dipoles (bohr) and traceless quadrupoles
   !> (bohr^2, xx xy yy xz yz zz). The first AO determines the moment origin.
   type :: gxtb_moments
      real(wp), allocatable :: s(:,:), dipole(:,:,:), quadrupole(:,:,:)
   end type

contains

!> Assemble isolated-molecule matrices from a matching basis and xyz(3,n) in bohr.
!> Optional s_h0 is the overlap of the H0 basis, NOT the H0 Hamiltonian.
!> Request derivatives shell by shell instead of materializing a 3N stack of matrices.
subroutine build_gxtb_moments(env,basis,xyz,moments,s_h0)
   type(TEnvironment), intent(inout) :: env
   type(gxtb_basis), intent(in) :: basis
   real(wp), intent(in) :: xyz(:,:)
   type(gxtb_moments), intent(out) :: moments
   real(wp), allocatable, optional, intent(out) :: s_h0(:,:)
   integer :: i, j, a, b, ia, ib, ni, nj, k, n, stat
   real(wp) :: vec(3), block(10,7,7)
   logical :: failed

   n = basis%nao
   if (n<=0 .or. any(shape(xyz)/=[3,basis%nat]) .or. .not.all(ieee_is_finite(xyz))) then
      call env%error('Invalid basis or molecular coordinates', 'build_gxtb_moments')
      return
   end if
   allocate(moments%s(n,n), moments%dipole(n,n,3), moments%quadrupole(n,n,6), stat=stat)
   if (stat==0 .and. present(s_h0)) allocate(s_h0(n,n),stat=stat)
   if (stat/=0) then
      call env%error('Cannot allocate g-xTB AO moments', 'build_gxtb_moments')
      return
   end if
   moments%s = 0.0_wp
   moments%dipole = 0.0_wp
   moments%quadrupole = 0.0_wp
   if (present(s_h0)) s_h0 = 0.0_wp
   do b=1,basis%nat
      do a=1,basis%nat
         vec = xyz(:,a)-xyz(:,b)
         if (dot_product(vec,vec)>basis%cutoff**2) cycle
         do j=basis%first_shell(b),basis%first_shell(b+1)-1
            ib = basis%first_ao(j)
            nj = basis%first_ao(j+1)-ib
            do i=basis%first_shell(a),basis%first_shell(a+1)-1
               ia = basis%first_ao(i)
               ni = basis%first_ao(i+1)-ia
               call gxtb_shell_pair(env,basis%scf(i),basis%scf(j),vec,block)
               call env%check(failed)
               if (failed) return
               moments%s(ia:ia+ni-1,ib:ib+nj-1) = block(1,:ni,:nj)
               do k=1,3
                  moments%dipole(ia:ia+ni-1,ib:ib+nj-1,k) = block(1+k,:ni,:nj)
               end do
               do k=1,6
                  moments%quadrupole(ia:ia+ni-1,ib:ib+nj-1,k) = block(4+k,:ni,:nj)
               end do
               if (present(s_h0)) then
                  call gxtb_shell_pair(env,basis%h0(i),basis%h0(j),vec,block)
                  call env%check(failed)
                  if (failed) return
                  s_h0(ia:ia+ni-1,ib:ib+nj-1) = block(1,:ni,:nj)
               end if
            end do
         end do
      end do
   end do
   ! Only S has the same origin in both directions. Preserve both D and Q blocks.
   call average_overlap(moments%s)
   if (present(s_h0)) call average_overlap(s_h0)
end subroutine build_gxtb_moments

!> Directional derivative of the full AO moment matrices for coordinate direction
!> dx and per-atom effective SCF-basis charge variation dqeff. Shell-pair
!> derivatives follow the ordered-pair convention of axtb 296b286 tangent.rs.
subroutine moments_tangent(env,basis,xyz,dx,dqeff,dints,screen_xyz)
   type(TEnvironment), intent(inout) :: env
   type(gxtb_basis), intent(in) :: basis
   real(wp), intent(in) :: xyz(:,:),dx(:,:),dqeff(:)
   type(gxtb_moments), intent(out) :: dints
   real(wp), optional, intent(in) :: screen_xyz(3,basis%nat)
   real(wp) :: screen_r2
   integer :: i,j,a,b,ia,ib,ni,nj,k,n,stat
   real(wp) :: vec(3),block(10,7,7),dr(10,7,7,3),dqi(10,7,7),dqj(10,7,7)
   logical :: failed

   n=basis%nao
   if (n<=0.or.any(shape(xyz)/=[3,basis%nat]).or.any(shape(dx)/=[3,basis%nat]) &
      & .or.size(dqeff)/=basis%nat.or..not.all(ieee_is_finite(xyz)) &
      & .or..not.all(ieee_is_finite(dx)).or..not.all(ieee_is_finite(dqeff))) then
      call env%error('Invalid moment tangent inputs','moments_tangent')
      return
   end if
   allocate(dints%s(n,n),dints%dipole(n,n,3),dints%quadrupole(n,n,6),stat=stat)
   if (stat/=0) then
      call env%error('Cannot allocate g-xTB moment tangents','moments_tangent')
      return
   end if
   dints%s=0.0_wp
   dints%dipole=0.0_wp
   dints%quadrupole=0.0_wp
   do b=1,basis%nat
      do a=1,basis%nat
         vec=xyz(:,a)-xyz(:,b)
         screen_r2=dot_product(vec,vec)
         if (present(screen_xyz)) screen_r2=sum((screen_xyz(:,a)-screen_xyz(:,b))**2)
         if (screen_r2>basis%cutoff**2) cycle
         do j=basis%first_shell(b),basis%first_shell(b+1)-1
            ib=basis%first_ao(j)
            nj=basis%first_ao(j+1)-ib
            do i=basis%first_shell(a),basis%first_shell(a+1)-1
               ia=basis%first_ao(i)
               ni=basis%first_ao(i+1)-ia
               call gxtb_shell_pair(env,basis%scf(i),basis%scf(j),vec,block,dr,dqi,dqj,screen_r2)
               call env%check(failed)
               if (failed) return
               dints%s(ia:ia+ni-1,ib:ib+nj-1)= &
                  & dr(1,:ni,:nj,1)*(dx(1,a)-dx(1,b)) &
                  & +dr(1,:ni,:nj,2)*(dx(2,a)-dx(2,b)) &
                  & +dr(1,:ni,:nj,3)*(dx(3,a)-dx(3,b)) &
                  & +dqi(1,:ni,:nj)*dqeff(a)+dqj(1,:ni,:nj)*dqeff(b)
               do k=1,3
                  dints%dipole(ia:ia+ni-1,ib:ib+nj-1,k)= &
                     & dr(1+k,:ni,:nj,1)*(dx(1,a)-dx(1,b)) &
                     & +dr(1+k,:ni,:nj,2)*(dx(2,a)-dx(2,b)) &
                     & +dr(1+k,:ni,:nj,3)*(dx(3,a)-dx(3,b)) &
                     & +dqi(1+k,:ni,:nj)*dqeff(a)+dqj(1+k,:ni,:nj)*dqeff(b)
               end do
               do k=1,6
                  dints%quadrupole(ia:ia+ni-1,ib:ib+nj-1,k)= &
                     & dr(4+k,:ni,:nj,1)*(dx(1,a)-dx(1,b)) &
                     & +dr(4+k,:ni,:nj,2)*(dx(2,a)-dx(2,b)) &
                     & +dr(4+k,:ni,:nj,3)*(dx(3,a)-dx(3,b)) &
                     & +dqi(4+k,:ni,:nj)*dqeff(a)+dqj(4+k,:ni,:nj)*dqeff(b)
               end do
            end do
         end do
      end do
   end do
   call average_overlap(dints%s)
end subroutine moments_tangent

!> Mixed directional derivative of the AO moments with respect to two
!> geometry/EEQ-basis directions. The four-point stencil differentiates only
!> the shell-local first tangent; no electronic-structure calculation is used.
subroutine moments_mixed(env,z,xyz,q,bcn,dx,dy,qx,qy,qxy,bx,by,bxy,out)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),q(:),bcn(:),dx(:,:),dy(:,:)
   real(wp), intent(in) :: qx(:),qy(:),qxy(:),bx(:),by(:),bxy(:)
   type(gxtb_moments), intent(out) :: out
   type(gxtb_basis) :: basis
   type(gxtb_moments) :: tangent
   integer, parameter :: offset(4)=[-2,-1,1,2]
   real(wp) :: t,h,dqeff(size(z))
   integer :: j,stat
   logical :: failed

   if (size(z)==0 .or. any(shape(xyz)/=[3,size(z)]) .or. any(shape(dx)/=[3,size(z)]) &
      & .or. any(shape(dy)/=[3,size(z)]) .or. size(q)/=size(z) .or. size(bcn)/=size(z) &
      & .or. size(qx)/=size(z) .or. size(qy)/=size(z) .or. size(qxy)/=size(z) &
      & .or. size(bx)/=size(z) .or. size(by)/=size(z) .or. size(bxy)/=size(z)) then
      call env%error('Invalid mixed moment derivative inputs','moments_mixed')
      return
   end if
   h=2.e-4_wp/max(1._wp,maxval(abs(dy)))
   call build_gxtb_basis(env,z,q-2.0_wp*h*qy,bcn-2.0_wp*h*by,basis)
   call env%check(failed)
   if (failed) return
   allocate(out%s(basis%nao,basis%nao),out%dipole(basis%nao,basis%nao,3), &
      & out%quadrupole(basis%nao,basis%nao,6),stat=stat)
   if (stat/=0) then
      call env%error('Cannot allocate mixed g-xTB AO moments','moments_mixed')
      return
   end if
   out%s = 0.0_wp
   out%dipole = 0.0_wp
   out%quadrupole = 0.0_wp
   do j=1,4
      t=offset(j)*h
      if (j>1) then
         call build_gxtb_basis(env,z,q+t*qy,bcn+t*by,basis)
         call env%check(failed)
         if (failed) return
      end if
      dqeff=basis%q_scf%dq*(qx+t*qxy)+basis%q_scf%dcn*(bx+t*bxy)
      call moments_tangent(env,basis,xyz+t*dy,dx,dqeff,tangent,screen_xyz=xyz)
      call env%check(failed)
      if (failed) return
      select case(j)
      case(1)
         out%s=out%s+tangent%s
         out%dipole=out%dipole+tangent%dipole
         out%quadrupole=out%quadrupole+tangent%quadrupole
      case(2)
         out%s=out%s-8.0_wp*tangent%s
         out%dipole=out%dipole-8.0_wp*tangent%dipole
         out%quadrupole=out%quadrupole-8.0_wp*tangent%quadrupole
      case(3)
         out%s=out%s+8.0_wp*tangent%s
         out%dipole=out%dipole+8.0_wp*tangent%dipole
         out%quadrupole=out%quadrupole+8.0_wp*tangent%quadrupole
      case(4)
         out%s=out%s-tangent%s
         out%dipole=out%dipole-tangent%dipole
         out%quadrupole=out%quadrupole-tangent%quadrupole
      end select
   end do
   out%s=out%s/(12.0_wp*h)
   out%dipole=out%dipole/(12.0_wp*h)
   out%quadrupole=out%quadrupole/(12.0_wp*h)
end subroutine moments_mixed

pure subroutine average_overlap(s)
   real(wp), intent(inout) :: s(:,:)
   integer :: i,j
   do j=1,size(s,2)
      do i=1,j-1
         s(i,j) = 0.5_wp*(s(i,j)+s(j,i))
         s(j,i) = s(i,j)
      end do
   end do
end subroutine average_overlap
end module xtb_gxtb_matrices
