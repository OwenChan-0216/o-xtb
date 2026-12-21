!> Molecular g-xTB 2.0.1 analytic gradient, adapted from axtb 296b286
!> crates/gxtb/src/gradient.rs (program conventions). Atomic units throughout.
module xtb_gxtb_gradient
   use, intrinsic :: ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_blas, only : mctc_gemm
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_scf, only : scf_options,scf_result,run_gxtb_scf
   use xtb_gxtb_geometry, only : gxtb_geometry,prepare_gxtb_geometry,geometry_gradient
   use xtb_gxtb_basis, only : gxtb_basis,build_gxtb_basis
   use xtb_gxtb_matrices, only : gxtb_moments,build_gxtb_moments
   use xtb_gxtb_integrals, only : gxtb_shell_pair
   use xtb_gxtb_h0, only : h0_response,one_electron
   use xtb_gxtb_electrostatics, only : moment_state,electrostatic_terms,electrostatic_gradient
   use xtb_gxtb_exchange, only : exchange_terms
   use xtb_gxtb_revd4, only : dispersion_terms
   implicit none
   private
   public :: run_gxtb_gradient
contains

!> One cold SCF at xyz (bohr), followed by dE/dxyz (Eh/bohr).
!> No gradient is allocated on failure. Charge in e, temperature in K.
subroutine run_gxtb_gradient(env,z,xyz,charge,opts,res,grad)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge
   type(scf_options), intent(in) :: opts
   type(scf_result), intent(out) :: res
   real(wp), allocatable, intent(out) :: grad(:,:)
   type(gxtb_geometry) :: g
   type(gxtb_basis) :: b
   type(gxtb_moments) :: ints
   type(moment_state) :: now,pot
   type(h0_response) :: h
   real(wp), allocatable :: p(:,:),m(:,:),ds(:,:),tmp(:,:),f(:,:,:),fm(:,:,:),vsh(:)
   real(wp) :: e(7),vd4(size(z)),ge(3,size(z)),gd(3,size(z)),gc(3,size(z)),wq(size(z)),wb(size(z))
   integer :: n,i,j,s,a,c
   logical :: failed
   call run_gxtb_scf(env,z,xyz,charge,opts,res)
   call env%check(failed)
   if (failed) return
   call prepare_gxtb_geometry(env,z,xyz,charge,g)
   call env%check(failed)
   if (failed) return
   call build_gxtb_basis(env,z,g%q,g%basis_cn,b)
   call env%check(failed)
   if (failed) return
   call build_gxtb_moments(env,b,xyz,ints)
   call env%check(failed)
   if (failed) return
   n=b%nao
   allocate(m(n,n),ds(n,n),tmp(n,n),vsh(b%nsh))
   ! Program mode: only potentials multiplying moment derivatives are
   ! evaluated at the input of the last Fock build, not at its output.
   p=sum(res%input_density,dim=3)
   m=0.0_wp
   if (size(res%density,3)==2) m=res%input_density(:,:,1)-res%input_density(:,:,2)
   call electrostatic_terms(env,z,xyz,g%scale,b,ints,p,m,e,f,state=pot)
   call env%check(failed)
   if (failed) return
   call exchange_terms(z,xyz,b,ints%s,pot%q,p,m,e(:2),f,fm,vsh)
   call dispersion_terms(z,xyz,pot%qa,e(:2),vd4)
   pot%vsh=pot%vsh+vsh+vd4(b%shell_atom)
   p=sum(res%density,dim=3)
   if (size(res%density,3)==2) m=res%density(:,:,1)-res%density(:,:,2)
   call electrostatic_terms(env,z,xyz,g%scale,b,ints,p,m,e,f,state=now)
   call env%check(failed)
   if (failed) return
   call exchange_terms(z,xyz,b,ints%s,now%q,p,m,e(:2),f,fm,ds=ds,grad=ge)
   deallocate(fm)
   call dispersion_terms(z,xyz,now%qa,e(:2),vd4,gd)
   call one_electron(env,z,xyz,g%cn,b,ints,f,p,now%dip,h)
   call env%check(failed)
   if (failed) return
   deallocate(f)
   call electrostatic_gradient(z,xyz,g%scale,g%dscale,b,now,h%grad,h%wc)
   do j=1,n
      c=b%ao_shell(j)
      do i=1,n
         a=b%ao_shell(i)
         ds(i,j)=ds(i,j)+0.5_wp*((pot%spin(a)+pot%spin(c))*m(i,j)-(pot%vsh(a)+pot%vsh(c))*p(i,j))
      end do
   end do
   ! Pulay term: subtract C diag(occupation * eigenvalue) C^T per spin.
   do s=1,size(res%density,3)
      do j=1,n
         tmp(:,j)=res%coeff(:,j,s)*res%eps(j,s)*res%occupations(j,s,res%iterations)
      end do
      call mctc_gemm(tmp,res%coeff(:,:,s),ds,transb='T',alpha=-1.0_wp,beta=1.0_wp)
   end do
   call contract_moments(env,b,xyz,p,ds,pot%vd+h%aniso,pot%vq,h)
   call env%check(failed)
   if (failed) return
   wq=h%ws*b%q_scf%dq+h%wh*b%q_h0%dq
   wb=h%ws*b%q_scf%dcn+h%wh*b%q_h0%dcn
   call geometry_gradient(env,g,wq,h%wc,wb,gc)
   call env%check(failed)
   if (failed) return
   gc=gc+h%grad+ge+gd
   if (.not.all(ieee_is_finite(gc))) then
      call env%error('Nonfinite g-xTB gradient','run_gxtb_gradient')
      return
   end if
   grad=gc
end subroutine

! Ordered blocks: dipoles and quadrupoles are relative to the row center.
subroutine contract_moments(env,b,xyz,p,ds,vd,vq,h)
   type(TEnvironment), intent(inout) :: env
   type(gxtb_basis), intent(in) :: b
   real(wp), intent(in) :: xyz(:,:),p(:,:),ds(:,:),vd(:,:),vq(:,:)
   type(h0_response), intent(inout) :: h
   real(wp) :: v(3),dv(3),block(10,7,7),dr(10,7,7,3),di(10,7,7),dj(10,7,7),w(10,7,7)
   integer :: i,j,a,c,u,t,ii,jj,k
   logical :: failed
   do i=1,b%nsh
      a=b%shell_atom(i)
      do j=1,b%nsh
         c=b%shell_atom(j)
         v=xyz(:,a)-xyz(:,c)
         if (dot_product(v,v)>b%cutoff**2) cycle
         call gxtb_shell_pair(env,b%scf(i),b%scf(j),v,block,dr,di,dj)
         call env%check(failed)
         if (failed) return
         w=0.0_wp
         do t=b%first_ao(j),b%first_ao(j+1)-1
            jj=t-b%first_ao(j)+1
            do u=b%first_ao(i),b%first_ao(i+1)-1
               ii=u-b%first_ao(i)+1
               w(:,ii,jj)=[ds(u,t),-p(u,t)*vd(:,a),-p(u,t)*vq(:,a)]
            end do
         end do
         h%ws(a)=h%ws(a)+sum(w*di)
         h%ws(c)=h%ws(c)+sum(w*dj)
         if (a==c) cycle
         do k=1,3
            dv(k)=sum(w*dr(:,:,:,k))
         end do
         h%grad(:,a)=h%grad(:,a)+dv
         h%grad(:,c)=h%grad(:,c)-dv
      end do
   end do
end subroutine
end module xtb_gxtb_gradient
