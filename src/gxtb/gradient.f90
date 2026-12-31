!> Molecular g-xTB 2.0.1 analytic gradient, adapted from axtb 296b286
!> crates/gxtb/src/gradient.rs (program conventions). Atomic units throughout.
module xtb_gxtb_gradient
   use, intrinsic :: ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_blas, only : mctc_gemm
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_scf, only : scf_options,scf_result,run_gxtb_scf
   use xtb_gxtb_fixed, only : gradient_workspace
   use xtb_gxtb_geometry, only : gxtb_geometry,prepare_gxtb_geometry,geometry_gradient
   use xtb_gxtb_basis, only : gxtb_basis,build_gxtb_basis
   use xtb_gxtb_matrices, only : gxtb_moments,build_gxtb_moments
   use xtb_gxtb_integrals, only : gxtb_shell_pair
   use xtb_gxtb_h0, only : h0_response,one_electron
   use xtb_gxtb_electrostatics, only : moment_state,electrostatic_terms,electrostatic_gradient
   use xtb_gxtb_exchange, only : exchange_terms
   use xtb_gxtb_revd4, only : dispersion_terms
   use xtb_gxtb_profile, only : profile_context,profile_scope,profile_start,profile_stop
   implicit none
   private
   public :: run_gxtb_gradient,gradient_functional
contains

!> One cold SCF at xyz (bohr), followed by dE/dxyz (Eh/bohr).
!> No gradient is allocated on failure. Charge in e, temperature in K.
subroutine run_gxtb_gradient(env,z,xyz,charge,opts,res,grad,profile,seed)
   use xtb_gxtb_restart, only : gxtb_snapshot
   type(gxtb_snapshot), optional, intent(in) :: seed
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge
   type(scf_options), intent(in) :: opts
   type(scf_result), intent(out) :: res
   real(wp), allocatable, intent(out) :: grad(:,:)
   type(profile_context), optional, target, intent(inout) :: profile
   type(gradient_workspace), target :: workspace
   type(profile_scope) :: scope
   logical :: failed
   call profile_start(profile,scope,'gradient.scf')
   call run_gxtb_scf(env,z,xyz,charge,opts,res,profile,workspace,seed)
   call profile_stop(scope)
   call env%check(failed)
   if (failed) return
   call gradient_shared(env,z,xyz,charge,res%input_density,res%density,res%density,grad, &
      & coeff=res%coeff,eps=res%eps,occupations=res%occupations,iteration=res%iterations, &
      & profile=profile,workspace=workspace)
end subroutine

!> Analytic gradient for supplied spin-resolved density and positive energy-weighted density.
!> Arrays are AO matrices; xyz and dipole are in bohr and e bohr respectively.
subroutine gradient_functional(env,z,xyz,charge,density,weighted,grad,dipole)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge,density(:,:,:),weighted(:,:,:)
   real(wp), allocatable, intent(out) :: grad(:,:)
   real(wp), optional, intent(out) :: dipole(3)
   logical :: failed
   if (size(xyz,1)/=3.or.size(xyz,2)/=size(z)) then
      call env%error('Invalid g-xTB gradient geometry shape','gradient_functional')
      return
   end if
   if (size(density,1)/=size(density,2).or.size(density,3)<1.or.size(density,3)>2.or. &
       any(shape(weighted)/=shape(density))) then
      call env%error('Invalid g-xTB density shape','gradient_functional')
      return
   end if
   if (.not.all(ieee_is_finite(xyz)).or..not.all(ieee_is_finite(density)).or. &
       .not.all(ieee_is_finite(weighted)).or..not.ieee_is_finite(charge)) then
      call env%error('Nonfinite g-xTB gradient input','gradient_functional')
      return
   end if
   call gradient_shared(env,z,xyz,charge,density,density,weighted,grad,dipole)
   call env%check(failed)
end subroutine

!> Shared derivative path; the original SCF route supplies distinct potential and energy densities.
subroutine gradient_shared(env,z,xyz,charge,potential_density,energy_density,weighted, &
      & grad,dipole,coeff,eps,occupations,iteration,profile,workspace)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z(:)
   real(wp), intent(in) :: xyz(:,:),charge,potential_density(:,:,:),energy_density(:,:,:),weighted(:,:,:)
   real(wp), allocatable, intent(out) :: grad(:,:)
   real(wp), optional, intent(out) :: dipole(3)
   real(wp), optional, intent(in) :: coeff(:,:,:),eps(:,:),occupations(:,:,:)
   integer, optional, intent(in) :: iteration
   type(profile_context), optional, target, intent(inout) :: profile
   type(gradient_workspace), optional, target, intent(in) :: workspace
   type(profile_scope) :: scope,part
   type(gxtb_geometry), target :: local_g
   type(gxtb_basis), target :: local_b
   type(gxtb_moments), target :: local_ints
   type(gxtb_geometry), pointer :: g
   type(gxtb_basis), pointer :: b
   type(gxtb_moments), pointer :: ints
   type(moment_state) :: now,pot
   type(h0_response) :: h
   real(wp), allocatable :: p(:,:),m(:,:),ds(:,:),tmp(:,:),f(:,:,:),fm(:,:,:),vsh(:)
   real(wp) :: e(7),vd4(size(z)),ge(3,size(z)),gd(3,size(z)),gc(3,size(z)),wq(size(z)),wb(size(z))
   integer :: n,i,j,s,a,c
   logical :: failed
   call profile_start(profile,scope,'gradient.initialization')
   if (present(workspace)) then
      g=>workspace%g
      b=>workspace%b; ints=>workspace%ints
   else
      g=>local_g
      b=>local_b; ints=>local_ints
      call prepare_gxtb_geometry(env,z,xyz,charge,g,profile)
      call env%check(failed)
      if (failed) return
      call profile_start(profile,part,'gradient.basis')
      call build_gxtb_basis(env,z,g%q,g%basis_cn,b)
      call profile_stop(part)
      call env%check(failed)
      if (failed) return
      call profile_start(profile,part,'gradient.moments_s_d_q')
      call build_gxtb_moments(env,b,xyz,ints)
      call profile_stop(part)
   end if
   call profile_stop(scope)
   call env%check(failed)
   if (failed) return
   n=b%nao
   if (size(potential_density,1)/=n.or.size(potential_density,2)/=n.or. &
       size(energy_density,1)/=n.or.size(energy_density,2)/=n.or. &
       size(weighted,1)/=n.or.size(weighted,2)/=n.or. &
       size(potential_density,3)/=size(energy_density,3).or. &
       size(weighted,3)/=size(energy_density,3)) then
      call env%error('g-xTB density dimensions do not match basis','gradient_shared')
      return
   end if
   allocate(m(n,n),ds(n,n),vsh(b%nsh))
   p=sum(potential_density,dim=3)
   m=0.0_wp
   if (size(potential_density,3)==2) m=potential_density(:,:,1)-potential_density(:,:,2)
   call profile_start(profile,scope,'gradient.electrostatics')
   call electrostatic_terms(env,z,xyz,g%scale,b,ints,p,m,e,f,state=pot)
   call profile_stop(scope)
   call env%check(failed)
   if (failed) return
   call profile_start(profile,scope,'gradient.exchange')
   call exchange_terms(z,xyz,b,ints%s,pot%q,p,m,e(:2),f,fm,vsh)
   call profile_stop(scope)
   call profile_start(profile,scope,'gradient.revd4')
   call dispersion_terms(z,xyz,pot%qa,e(:2),vd4)
   call profile_stop(scope)
   pot%vsh=pot%vsh+vsh+vd4(b%shell_atom)
   p=sum(energy_density,dim=3)
   if (size(energy_density,3)==2) m=energy_density(:,:,1)-energy_density(:,:,2)
   call profile_start(profile,scope,'gradient.electrostatics')
   call electrostatic_terms(env,z,xyz,g%scale,b,ints,p,m,e,f,state=now)
   call profile_stop(scope)
   call env%check(failed)
   if (failed) return
   call profile_start(profile,scope,'gradient.exchange')
   call exchange_terms(z,xyz,b,ints%s,now%q,p,m,e(:2),f,fm,ds=ds,grad=ge)
   call profile_stop(scope)
   deallocate(fm)
   call profile_start(profile,scope,'gradient.revd4')
   call dispersion_terms(z,xyz,now%qa,e(:2),vd4,gd)
   call profile_stop(scope)
   call profile_start(profile,scope,'gradient.h0')
   call one_electron(env,z,xyz,g%cn,b,ints,f,p,now%dip,h)
   call profile_stop(scope)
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
   if (present(coeff).and.present(eps).and.present(occupations).and.present(iteration)) then
      allocate(tmp(n,n))
      do s=1,size(energy_density,3)
         do j=1,n
            tmp(:,j)=coeff(:,j,s)*eps(j,s)*occupations(j,s,iteration)
         end do
         call mctc_gemm(tmp,coeff(:,:,s),ds,transb='T',alpha=-1.0_wp,beta=1.0_wp)
      end do
   else
      ds=ds-sum(weighted,dim=3)
   end if
   call profile_start(profile,scope,'gradient.contraction')
   call contract_moments(env,b,xyz,p,ds,pot%vd+h%aniso,pot%vq,h)
   call profile_stop(scope)
   call env%check(failed)
   if (failed) return
   wq=h%ws*b%q_scf%dq+h%wh*b%q_h0%dq
   wb=h%ws*b%q_scf%dcn+h%wh*b%q_h0%dcn
   call profile_start(profile,scope,'gradient.geometry')
   call geometry_gradient(env,g,wq,h%wc,wb,gc)
   call profile_stop(scope)
   call env%check(failed)
   if (failed) return
   gc=gc+h%grad+ge+gd
   if (.not.all(ieee_is_finite(gc))) then
      call env%error('Nonfinite g-xTB gradient','gradient_shared')
      return
   end if
   grad=gc
   if (present(dipole)) dipole=sum(spread(now%qa,1,3)*xyz,dim=2)+sum(now%dip,dim=2)
end subroutine

! Ordered blocks: dipoles and quadrupoles are relative to the row center.
subroutine contract_moments(env,b,xyz,p,ds,vd,vq,h)
   type(TEnvironment), intent(inout) :: env
   type(gxtb_basis), intent(in) :: b
   real(wp), intent(in) :: xyz(:,:),p(:,:),ds(:,:),vd(:,:),vq(:,:)
   type(h0_response), intent(inout) :: h
   real(wp) :: v(3),dv(3),dr(10,7,7,3),di(10,7,7),dj(10,7,7),w(10,7,7)
   integer :: i,j,a,c,u,t,ii,jj,k
   logical :: failed
   do i=1,b%nsh
      a=b%shell_atom(i)
      do j=1,b%nsh
         c=b%shell_atom(j)
         v=xyz(:,a)-xyz(:,c)
         if (dot_product(v,v)>b%cutoff**2) cycle
         call gxtb_shell_pair(env,b%scf(i),b%scf(j),v,dr=dr,dqi=di,dqj=dj)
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
