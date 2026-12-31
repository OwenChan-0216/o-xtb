! SPDX-License-Identifier: LGPL-3.0-or-later
!> Project a converged g-xTB density between molecular q-vSZP AO bases.
!> Coordinates are in bohr, overlap and density are dimensionless.
module xtb_gxtb_projection
   use ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_lapack, only : lapack_getrf,lapack_getrs
   use xtb_mctc_blas, only : mctc_gemm
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_scf_types, only : scf_result
   use xtb_gxtb_geometry, only : gxtb_geometry,prepare_gxtb_geometry
   use xtb_gxtb_basis, only : gxtb_basis,build_gxtb_basis
   use xtb_gxtb_integrals, only : gxtb_shell_pair
   implicit none
   private
   public :: project_gxtb_density
contains

!> Project orbitals through the ordered cross overlap and re-orthonormalize
!> occupied columns in the target metric, retaining their original occupations.
subroutine project_gxtb_density(env,z,xyz,charge,ref,s,density)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge,s(:,:)
   type(scf_result), intent(in) :: ref
   real(wp), allocatable, intent(out) :: density(:,:,:)
   type(gxtb_geometry) :: new_geometry,old_geometry
   type(gxtb_basis) :: new_basis,old_basis
   real(wp), allocatable :: cross(:,:),rhs(:,:),lu(:,:),candidate(:,:),occ(:),c(:,:)
   integer, allocatable :: piv(:)
   real(wp) :: moments(10,7,7),vec(3),norm2,trace,expected,tol
   integer :: nold,nnew,ns,iter,spin,i,j,a,b,ia,ib,ni,nj,k,l,info,stat
   logical :: failed

   if (size(z)==0.or.any(shape(xyz)/=[3,size(z)]).or..not.ieee_is_finite(charge) &
      & .or..not.all(ieee_is_finite(xyz))) then
      call env%error('Invalid target geometry or charge','project_gxtb_density')
      return
   end if
   if (.not.ref%converged.or.ref%iterations<1) then
      call env%error('Reference SCF state is incomplete or unconverged','project_gxtb_density')
      return
   end if
   if (.not.allocated(ref%atoms).or..not.allocated(ref%coordinates).or..not.allocated(ref%coeff) &
      & .or..not.allocated(ref%occupations).or..not.allocated(ref%eps)) then
      call env%error('Reference SCF state is incomplete or unconverged','project_gxtb_density')
      return
   end if
   if (size(ref%atoms)/=size(z).or.any(shape(ref%coordinates)/=[3,size(z)]).or..not.ieee_is_finite(ref%charge)) then
      call env%error('Reference molecule has incompatible dimensions or charge','project_gxtb_density')
      return
   end if
   if (any(ref%atoms/=z).or.charge/=ref%charge) then
      call env%error('Reference molecule is incompatible with target','project_gxtb_density')
      return
   end if
   nold=size(ref%coeff,1)
   ns=size(ref%coeff,3)
   iter=ref%iterations
   if (nold<1.or.size(ref%coeff,2)/=nold.or.size(ref%eps,1)/=nold &
      & .or.size(ref%eps,2)/=ns.or.size(ref%occupations,1)/=nold &
      & .or.size(ref%occupations,2)/=ns.or.size(ref%occupations,3)<iter &
      & .or.ns<1.or.ns>2) then
      call env%error('Reference orbital dimensions are inconsistent','project_gxtb_density')
      return
   end if
   if (.not.all(ieee_is_finite(ref%coeff)).or..not.all(ieee_is_finite(ref%occupations(:,:,iter))) &
      & .or..not.all(ieee_is_finite(ref%coordinates))) then
      call env%error('Reference orbitals or occupations are nonfinite','project_gxtb_density')
      return
   end if
   if (any(ref%occupations(:,:,iter)<0.0_wp)) then
      call env%error('Reference has a negative orbital occupation','project_gxtb_density')
      return
   end if
   if (size(s,1)<1.or.size(s,2)/=size(s,1).or..not.all(ieee_is_finite(s))) then
      call env%error('Invalid target AO overlap','project_gxtb_density')
      return
   end if
   nnew=size(s,1)
   call prepare_gxtb_geometry(env,z,xyz,charge,new_geometry)
   call env%check(failed)
   if (failed) return
   call build_gxtb_basis(env,z,new_geometry%q,new_geometry%basis_cn,new_basis)
   call env%check(failed)
   if (failed) return
   call prepare_gxtb_geometry(env,ref%atoms,ref%coordinates,ref%charge,old_geometry)
   call env%check(failed)
   if (failed) return
   call build_gxtb_basis(env,ref%atoms,old_geometry%q,old_geometry%basis_cn,old_basis)
   call env%check(failed)
   if (failed) return
   if (new_basis%nao/=nnew.or.old_basis%nao/=nold) then
      call env%error('Target or reference overlap dimension does not match its q-vSZP basis','project_gxtb_density')
      return
   end if

   allocate(cross(nnew,nold),rhs(nnew,nold),lu(nnew,nnew),piv(nnew),stat=stat)
   if (stat/=0) then
      call env%error('Cannot allocate orbital projection workspace','project_gxtb_density')
      return
   end if
   cross=0.0_wp
   do b=1,old_basis%nat
      do a=1,new_basis%nat
         vec=xyz(:,a)-ref%coordinates(:,b)
         if (dot_product(vec,vec)>max(new_basis%cutoff,old_basis%cutoff)**2) cycle
         do j=old_basis%first_shell(b),old_basis%first_shell(b+1)-1
            ib=old_basis%first_ao(j)
            nj=old_basis%first_ao(j+1)-ib
            do i=new_basis%first_shell(a),new_basis%first_shell(a+1)-1
               ia=new_basis%first_ao(i)
               ni=new_basis%first_ao(i+1)-ia
               call gxtb_shell_pair(env,new_basis%scf(i),old_basis%scf(j),vec,moments)
               call env%check(failed)
               if (failed) return
               cross(ia:ia+ni-1,ib:ib+nj-1)=moments(1,:ni,:nj)
            end do
         end do
      end do
   end do
   if (.not.all(ieee_is_finite(cross))) then
      call env%error('Nonfinite target-reference cross overlap','project_gxtb_density')
      return
   end if

   allocate(density(nnew,nnew,ns),occ(nold),candidate(nnew,nold),c(nnew,nold),stat=stat)
   if (stat/=0) then
      call env%error('Cannot allocate projected density','project_gxtb_density')
      return
   end if
   density=0.0_wp
   lu=s
   call lapack_getrf(nnew,nnew,lu,nnew,piv,info)
   if (info/=0) then
      call env%error('Singular target AO overlap in orbital projection','project_gxtb_density')
      return
   end if
   do spin=1,ns
      occ=ref%occupations(:,spin,iter)
      if (count(occ>0.0_wp)>nnew) then
         call env%error('More occupied reference orbitals than target basis functions','project_gxtb_density')
         return
      end if
      call mctc_gemm(cross,ref%coeff(:,:,spin),rhs)
      call lapack_getrs('N',nnew,nold,lu,nnew,piv,rhs,nnew,info)
      if (info/=0.or..not.all(ieee_is_finite(rhs))) then
         call env%error('Failed to solve target-metric orbital projection','project_gxtb_density')
         return
      end if
      c=0.0_wp
      k=0
      do i=1,nold
         if (occ(i)<=0.0_wp) cycle
         k=k+1
         c(:,k)=rhs(:,i)
         do l=1,2
            do j=1,k-1
               c(:,k)=c(:,k)-c(:,j)*dot_product(candidate(:,j),c(:,k))
            end do
         end do
         norm2=dot_product(c(:,k),matmul(s,c(:,k)))
         tol=100.0_wp*epsilon(1.0_wp)*max(1.0_wp,maxval(abs(c(:,k)))**2*maxval(sum(abs(s),dim=2)))
         if (.not.ieee_is_finite(norm2)) then
            call env%error('Nonfinite projected orbital norm','project_gxtb_density')
            return
         end if
         if (norm2<=tol) then
            call env%error('Projected occupied orbitals are rank deficient','project_gxtb_density')
            return
         end if
         c(:,k)=c(:,k)/sqrt(norm2)
         ! Store S*C once per occupied column: cubic rather than quartic work.
         candidate(:,k)=matmul(s,c(:,k))
         do a=1,nnew
            do b=1,nnew
               density(a,b,spin)=density(a,b,spin)+occ(i)*c(a,k)*c(b,k)
            end do
         end do
      end do
      expected=sum(occ)
      trace=sum(density(:,:,spin)*transpose(s))
      if (.not.ieee_is_finite(trace).or.abs(trace-expected)>1.0e-8_wp*max(1.0_wp,expected)) then
         call env%error('Projected density fails the electron-trace check','project_gxtb_density')
         return
      end if
   end do
   if (.not.all(ieee_is_finite(density))) call env%error('Projected density is nonfinite','project_gxtb_density')
end subroutine project_gxtb_density


end module xtb_gxtb_projection
