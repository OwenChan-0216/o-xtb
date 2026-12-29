! Standalone smoke test and overhead probe for xtb_gxtb_profile.
program profile_timer_test
   use, intrinsic :: iso_fortran_env, only : int64, output_unit
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment,init
   use xtb_gxtb_profile, only : profile_context, profile_scope, profile_start, profile_stop, &
      profile_count, profile_metric, profile_write
   implicit none
   type(profile_context), target :: profile
   type(TEnvironment) :: env
   logical :: written
   integer :: i
   integer(int64) :: before, after, rate
   real(wp) :: disabled_s, enabled_s
   type(profile_scope) :: inactive

   ! An absent optional context is inert and must not require initialized state.
   call profile_start(scope=inactive, label='disabled')
   call profile_stop(inactive)

   call exercise(profile)
   call profile_write(profile, output_unit, .true., written)
   if (.not.written) then
      call init(env)
      call env%error('profile_write failed')
      call env%checkpoint('Timer check failed')
   end if

   call system_clock(before, rate)
   do i = 1, 100000
      call profile_start(scope=inactive, label='disabled')
      call profile_stop(inactive)
   end do
   call system_clock(after)
   disabled_s = real(after-before, wp) / real(rate, wp)

   call system_clock(before, rate)
   do i = 1, 100000
      call profile_start(profile, inactive, 'overhead')
      call profile_stop(inactive)
   end do
   call system_clock(after)
   enabled_s = real(after-before, wp) / real(rate, wp)
   write(output_unit, '(a,es12.4,a,es12.4)') 'overhead disabled_s=', disabled_s, &
      ' enabled_s=', enabled_s

contains
   subroutine exercise(context)
      type(profile_context), target, intent(inout) :: context
      type(profile_scope) :: outer_scope, inner_scope
      call profile_start(context, outer_scope, 'repeated')
      call profile_start(context, inner_scope, 'repeated')
      call profile_count(context, 'iterations', 3)
      call profile_metric(context, 'residual', 1.25_wp)
      call profile_stop(inner_scope)
      call profile_metric(context, 'residual', 0.75_wp)
      ! outer_scope is finalized automatically at routine return.
   end subroutine exercise
end program profile_timer_test
