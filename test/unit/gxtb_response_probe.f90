! SPDX-License-Identifier: LGPL-3.0-or-later
!> Compare a single CPKS direction with independent displaced cold SCFs.
!> No Hessian: the fixed-density perturbation is numerical only in this test.
program gxtb_response_probe
   use ieee_arithmetic, only : ieee_value,ieee_quiet_nan,ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   use xtb_mctc_convert, only : aatoau
   use xtb_type_environment, only : TEnvironment,init
   use xtb_gxtb_fixed, only : fixed_geometry,prepare_fixed,initial_fock,evaluate_fixed
   use xtb_gxtb_scf, only : scf_options,scf_result,run_gxtb_scf
   use xtb_gxtb_response, only : response_result,solve_gxtb_response
   implicit none
   type(TEnvironment) :: env
   real(wp) :: water(3,3),oxygen(3,2)
   call init(env)
   water=reshape([0._wp,0._wp,0._wp,.96_wp,0._wp,0._wp,-.24_wp,.93_wp,0._wp],[3,3])*aatoau
   oxygen=0._wp; oxygen(1,2)=1.21_wp*aatoau
   call probe([8,1,1],water,0,0._wp)
   call probe([8,8],oxygen,2,0._wp)
   call probe([8,1,1],water,0,15000._wp)
   call probe([8,1,1],water,0,40000._wp)
   call probe([8,8],oxygen,2,15000._wp)
contains
   subroutine require(ok,msg)
      logical, intent(in) :: ok
      character(*), intent(in) :: msg
      if (.not.ok) call env%error(msg,'gxtb-response')
      call env%checkpoint('g-xTB response regression failed')
   end subroutine

   subroutine probe(z,xyz,uhf,t)
      integer, intent(in) :: z(:),uhf
      real(wp), intent(in) :: xyz(:,:),t
      real(wp), parameter :: h=1.e-4_wp
      type(scf_result) :: ref,r
      type(scf_options) :: opts
      type(response_result) :: resp,other
      type(fixed_geometry) :: state,displaced
      integer :: n,ns,i,k,s,n2
      logical :: failed
      real(wp) :: core,x(3,size(z)),energy(14),neutral,dx,err(3),dn
      real(wp), allocatable :: p(:,:),m(:,:),sao(:,:),guess(:,:),parts(:,:,:),b(:,:,:),sy(:,:), &
         & left(:,:,:,:),right(:,:,:,:),fd(:,:,:,:),co(:,:),v(:,:,:),old(:,:,:,:)
      opts%uhf=uhf; opts%temperature=t; opts%accuracy=1.e-7_wp
      call prepare_fixed(env,z,xyz,0._wp,state,n,core)
      call run_gxtb_scf(env,z,xyz,0._wp,opts,ref)
      call env%checkpoint('reference SCF failed')
      ns=size(ref%density,3)
      p=sum(ref%density,dim=3)
      allocate(m(n,n),b(n,n,ns),sy(n,n),v(n,n,ns),left(n,n,ns,3),right(n,n,ns,3))
      m=0._wp; b=0._wp; sy=0._wp
      if (ns==2) m=ref%density(:,:,1)-ref%density(:,:,2)
      if (t>0._wp) then
         associate(occ=>ref%occupations(:,:,ref%iterations))
            if (ns==1) then
               call require(occ(5,1)>1.e-4_wp,'thermal case needs populated virtuals')
               if (t==40000._wp) call require(occ(5,1)>0.01_wp,'hot case needs appreciable smearing')
            else
               call require(occ(8,1)>1.e-4_wp.and.occ(6,2)>1.e-4_wp,'both spin channels must smear')
            end if
         end associate
      end if
      do i=-1,1,2
         x=xyz; x(1,2)=x(1,2)+i*h
         call prepare_fixed(env,z,x,0._wp,displaced,n2,core)
         call env%checkpoint('perturbed setup failed')
         call initial_fock(env,displaced,sao,neutral,guess)
         call evaluate_fixed(env,displaced,p,m,energy,parts)
         call env%checkpoint('fixed-density perturbation failed')
         sy=sy+i*sao
         do s=1,ns
            b(:,:,s)=b(:,:,s)+i*(sum(parts(:,:,:6),dim=3)+sum(parts(:,:,8:14),dim=3))
            if (ns==2) b(:,:,s)=b(:,:,s)+i*(3-2*s)*(parts(:,:,7)+parts(:,:,15)+parts(:,:,16))
         end do
      end do
      b=b/(2*h); sy=sy/(2*h)
      call solve_gxtb_response(env,state,ref,t,b,sy,resp,tol=1.e-11_wp)
      call env%checkpoint('CPKS failed')
      call require(resp%converged.and.resp%iterations>0.and.resp%residual<1.e-10_wp,'bad Krylov status')
      do s=1,ns
         dn=sum(resp%dp(:,:,s)*ref%overlap)+sum(ref%density(:,:,s)*sy)
         call require(abs(dn)<1.e-9_wp,'electron number response')
         call require(maxval(abs(resp%dp(:,:,s)-transpose(resp%dp(:,:,s))))<1.e-10_wp,'asymmetric dP')
      end do
      ! Only the independent oracle uses displaced, re-converged orbitals.
      do k=1,2
         dx=0.001_wp/k
         do i=-1,1,2
            x=xyz; x(1,2)=x(1,2)+dx*i
            call run_gxtb_scf(env,z,x,0._wp,opts,r)
            call env%checkpoint('independent displaced SCF failed')
            right(:,:,:,1)=r%density
            do s=1,ns
               co=r%coeff(:,:,s)*spread(r%occupations(:,s,r%iterations)*r%eps(:,s),1,n)
               right(:,:,s,2)=matmul(co,transpose(r%coeff(:,:,s)))
            end do
            right(:,:,:,3)=r%mixed
            if (i==-1) left=right
         end do
         fd=(right-left)/(2*dx)
         if (k==1) old=fd
      end do
      fd=(4*fd-old)/3
      err=[maxval(abs(resp%dp-fd(:,:,:,1))),maxval(abs(resp%dw-fd(:,:,:,2))),maxval(abs(resp%df-fd(:,:,:,3)))]
      write(*,'(a,i1,f10.1,i5,4es14.5)') 'uhf,T,iterations,residual,dP,dW,dF ',uhf,t,resp%iterations,resp%residual,err
      call require(all(ieee_is_finite(err)),'nonfinite directional derivative')
      call require(all(err<1.e-7_wp),'CPKS differs from cold SCF extrapolation')
      call solve_gxtb_response(env,state,ref,t,-b,-sy,other,tol=1.e-11_wp)
      call env%checkpoint('reversed perturbation failed')
      call require(maxval(abs(resp%dp+other%dp))<1.e-10_wp,'response sign')
      v=0._wp
      call solve_gxtb_response(env,state,ref,t,v,sy*0._wp,other)
      call env%checkpoint('zero perturbation failed')
      call require(other%converged.and.other%iterations==0.and.maxval(abs(other%dp))==0._wp,'zero RHS')
      ! Uniform spin-channel energy shifts leave P unchanged even at finite T.
      do s=1,ns
         v(:,:,s)=ref%overlap*real(s,wp)
      end do
      call solve_gxtb_response(env,state,ref,t,v,sy*0._wp,other,tol=1.e-11_wp)
      call env%checkpoint('uniform shift failed')
      call require(other%iterations==0,'exact energy gauge generated a spurious Krylov RHS')
      do s=1,ns
         call require(maxval(abs(other%dp(:,:,s)))<1.e-9_wp,'spurious shift in density')
         call require(maxval(abs(other%dw(:,:,s)-s*ref%density(:,:,s)))<1.e-8_wp,'wrong energy zero')
      end do
      if (t>0._wp) then
         block
            type(TEnvironment) :: bad
            call init(bad)
            ! Relabel a valid thermal snapshot without changing P, C or F.
            ref%temperature=2*t
            call solve_gxtb_response(bad,state,ref,2*t,b,sy,other)
            call bad%check(failed)
            call require(failed.and..not.other%converged,'relabeled thermal occupations accepted')
            ref%temperature=t
         end block
      end if
      if (uhf/=0.or.t>0._wp) return
      do k=1,8
         block
            type(TEnvironment) :: bad
            call init(bad)
            select case(k)
            case(1)
               call solve_gxtb_response(bad,state,ref,t,b,sy,other,tol=1.e-12_wp,max_iter=1)
            case(2)
               call solve_gxtb_response(bad,displaced,ref,t,b,sy,other)
            case(3)
               call solve_gxtb_response(bad,state,ref,t+1._wp,b,sy,other)
            case(4)
               call solve_gxtb_response(bad,state,ref,t,b(:n-1,:,:),sy,other)
            case(5)
               v=b; v(1,1,1)=ieee_value(0._wp,ieee_quiet_nan)
               call solve_gxtb_response(bad,state,ref,t,v,sy,other)
            case(6)
               call solve_gxtb_response(bad,state,ref,t,b,sy,other,tol=ieee_value(0._wp,ieee_quiet_nan))
            case(7)
               ref%electrons(1,ref%iterations)=ref%electrons(1,ref%iterations)+1._wp
               call solve_gxtb_response(bad,state,ref,t,b,sy,other)
               ref%electrons(1,ref%iterations)=sum(ref%density(:,:,1)*ref%overlap)
            case(8)
               ref%coeff(:,n,1)=0._wp
               call solve_gxtb_response(bad,state,ref,t,b,sy,other)
            end select
            call bad%check(failed)
            call require(failed.and..not.other%converged.and..not.allocated(other%dp).and. &
               & .not.allocated(other%df).and..not.allocated(other%dw),'invalid input or solver failure accepted')
         end block
      end do
   end subroutine
end program
