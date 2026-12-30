!> Lightweight opt-in profiling for g-xTB routines.
!! The JSON document written by profile_write has schema:
!! {"success":boolean,"sections":[{"name":string,"calls":integer,
!! "inclusive_s":number,"exclusive_s":number}],"counters":{label:integer},
!! "metrics":{label:{"last":number,"max":number}},"scf_history":[...]}. Times are seconds. Section
!! values aggregate all invocations of a label; exclusive time subtracts
!! directly nested sections. No process-global state is used.
module xtb_gxtb_profile
   use, intrinsic :: iso_fortran_env, only : int64
   use, intrinsic :: ieee_arithmetic, only : ieee_is_finite
   use xtb_mctc_accuracy, only : wp
   implicit none
   private

   public :: profile_context, profile_scope
   public :: profile_start, profile_stop, profile_count, profile_metric, profile_write

   public :: profile_iteration, profile_set, profile_bytes

   !> One completed cold SCF iteration; energies in hartree, wall time in seconds.
   type :: iteration_record
      integer :: step
      real(wp) :: energy,residual,seconds
      logical :: converged
   end type

   !> Accumulated timings for one label in seconds.
   type :: profile_section
      character(len=:), allocatable :: name
      integer(int64) :: calls = 0_int64
      real(wp) :: inclusive_s = 0.0_wp
      real(wp) :: exclusive_s = 0.0_wp
   end type profile_section

   type :: profile_counter
      character(len=:), allocatable :: name
      integer(int64) :: value = 0_int64
   end type profile_counter

   type :: profile_metric_value
      character(len=:), allocatable :: name
      real(wp) :: last = 0.0_wp
      real(wp) :: max = 0.0_wp
      logical :: value_is_first = .true.
   end type profile_metric_value

   type :: profile_frame
      integer :: section = 0
      integer(int64) :: token = 0_int64
      integer(int64) :: started = 0_int64
      integer(int64) :: child_ticks = 0_int64
   end type profile_frame

   !> Owned by a single serial calculation, never shared between threads.
   type :: profile_context
      private
      type(iteration_record), allocatable :: history(:)
      integer :: used=0
      type(profile_section), allocatable :: sections(:)
      type(profile_counter), allocatable :: counters(:)
      type(profile_metric_value), allocatable :: metrics(:)
      type(profile_frame), allocatable :: frames(:)
      integer :: depth = 0
      integer(int64) :: next_token = 0_int64
   end type profile_context

   !> Lexical section; its context must outlive the scope.
   type :: profile_scope
      private
      type(profile_context), pointer :: profile => null()
      integer(int64) :: token = 0_int64
      logical :: active = .false.
   contains
      final :: finalize_profile_scope
   end type profile_scope

contains

   !> Start a nested section; absent context disables timing.
   subroutine profile_start(profile, scope, label)
      type(profile_context), optional, target, intent(inout) :: profile
      type(profile_scope), intent(out) :: scope
      character(len=*), intent(in) :: label
      integer(int64) :: tick, rate
      integer :: index

      scope%active = .false.
      nullify(scope%profile)
      scope%token = 0_int64
      if (.not. present(profile)) return

      index = section_index(profile, label)
      profile%depth = profile%depth + 1
      call ensure_frames(profile, profile%depth)
      profile%next_token = profile%next_token + 1_int64
      call system_clock(count=tick, count_rate=rate)
      profile%frames(profile%depth)%section = index
      profile%frames(profile%depth)%token = profile%next_token
      profile%frames(profile%depth)%started = tick
      profile%frames(profile%depth)%child_ticks = 0_int64
      profile%sections(index)%calls = profile%sections(index)%calls + 1_int64
      scope%profile => profile
      scope%token = profile%next_token
      scope%active = .true.
   end subroutine profile_start

   !> Close an active section, with repeated closes a no-op.
   subroutine profile_stop(scope)
      type(profile_scope), intent(inout) :: scope
      integer(int64) :: tick, rate
      integer :: frame, first, idx
      integer(int64) :: elapsed, exclusive
      type(profile_context), pointer :: profile

      if (.not. scope%active) return
      profile => scope%profile
      if (.not. associated(profile)) then
         scope%active = .false.
         return
      end if
      first = find_frame(profile, scope%token)
      if (first > 0) then
         ! Finalization order of local variables is unspecified. Unwind all
         ! remaining children first even on an early return from a failure.
         call system_clock(count=tick, count_rate=rate)
         do frame=profile%depth,first,-1
            idx=profile%frames(frame)%section
            elapsed=max(0_int64,tick-profile%frames(frame)%started)
            exclusive=max(0_int64,elapsed-profile%frames(frame)%child_ticks)
            if (rate>0_int64) then
               associate(s=>profile%sections(idx))
                  s%inclusive_s=s%inclusive_s+real(elapsed,wp)/real(rate,wp)
                  s%exclusive_s=s%exclusive_s+real(exclusive,wp)/real(rate,wp)
               end associate
            end if
            if (frame>1) profile%frames(frame-1)%child_ticks=profile%frames(frame-1)%child_ticks+elapsed
         end do
         profile%depth=first-1
      end if
      scope%active = .false.
      nullify(scope%profile)
   end subroutine profile_stop

   subroutine finalize_profile_scope(scope)
      type(profile_scope), intent(inout) :: scope
      call profile_stop(scope)
   end subroutine finalize_profile_scope

   !> Accumulate a dimensionless work count.
   subroutine profile_count(profile, label, value)
      type(profile_context), optional, intent(inout) :: profile
      character(len=*), intent(in) :: label
      integer, intent(in) :: value
      integer :: index
      if (.not. present(profile)) return
      index = counter_index(profile, label)
      profile%counters(index)%value = profile%counters(index)%value + int(value, int64)
   end subroutine profile_count

   !> Set an absolute dimension instead of summing it over repeated SCFs.
   subroutine profile_set(profile,label,value)
      type(profile_context), optional, intent(inout) :: profile
      character(*), intent(in) :: label
      integer, intent(in) :: value
      integer :: idx
      if (.not.present(profile)) return
      idx=counter_index(profile,label)
      profile%counters(idx)%value=int(value,int64)
   end subroutine

   !> Last allocated extent of a selected real(wp) array, in bytes (not RSS).
   subroutine profile_bytes(profile,label,elements)
      type(profile_context), optional, intent(inout) :: profile
      character(*), intent(in) :: label
      integer(int64), intent(in) :: elements
      integer(int64), parameter :: width=storage_size(0.0_wp)/8
      integer :: idx
      if (.not.present(profile)) return
      if (elements<0.or.elements>huge(elements)/width) return
      idx=counter_index(profile,label)
      profile%counters(idx)%value=elements*width
   end subroutine

   !> Track the most recent and maximum value (units depend on label).
   subroutine profile_metric(profile, label, value)
      type(profile_context), optional, intent(inout) :: profile
      character(len=*), intent(in) :: label
      real(wp), intent(in) :: value
      integer :: index
      if (.not. present(profile)) return
      index = metric_index(profile, label)
      profile%metrics(index)%last = value
      if (profile%metrics(index)%value_is_first) then
         profile%metrics(index)%max = value
         profile%metrics(index)%value_is_first = .false.
      else
         profile%metrics(index)%max = max(profile%metrics(index)%max, value)
      end if
   end subroutine profile_metric

   !> Record one completed iteration before closing the SCF iteration scope.
   subroutine profile_iteration(profile,step,energy,residual,converged)
      type(profile_context), intent(inout) :: profile
      integer, intent(in) :: step
      real(wp), intent(in) :: energy,residual
      logical, intent(in) :: converged
      type(iteration_record), allocatable :: tmp(:)
      integer(int64) :: now,rate
      real(wp) :: seconds
      call system_clock(now,rate)
      seconds=real(now-profile%frames(profile%depth)%started,wp)/real(max(rate,1_int64),wp)
      if (.not.allocated(profile%history)) allocate(profile%history(32))
      if (profile%used==size(profile%history)) then
         allocate(tmp(2*profile%used))
         tmp(:profile%used)=profile%history
         call move_alloc(tmp,profile%history)
      end if
      profile%used=profile%used+1
      profile%history(profile%used)=iteration_record(step,energy,residual,seconds,converged)
   end subroutine

   !> Write a separate diagnostic document, including partial work on failure.
   subroutine profile_write(profile, unit, success, written)
      type(profile_context), intent(in) :: profile
      integer, intent(in) :: unit
      logical, intent(in) :: success
      logical, optional, intent(out) :: written
      integer :: i, io_status
      character(len=:), allocatable :: line
      if (present(written)) written = .false.
      line = '{"success":' // logical_string(success) // ',"sections":['
      do i = 1, section_count(profile)
         if (i > 1) line = line // ','
         line = line // '{"name":' // json_string(profile%sections(i)%name) // &
            ',"calls":' // int_string(profile%sections(i)%calls) // &
            ',"inclusive_s":' // real_string(profile%sections(i)%inclusive_s) // &
            ',"exclusive_s":' // real_string(profile%sections(i)%exclusive_s) // '}'
      end do
      line = line // '],"counters":{'
      do i = 1, counter_count(profile)
         if (i > 1) line = line // ','
         line = line // json_string(profile%counters(i)%name) // ':' // &
            int_string(profile%counters(i)%value)
      end do
      line = line // '},"metrics":{'
      do i = 1, metric_count(profile)
         if (i > 1) line = line // ','
         line = line // json_string(profile%metrics(i)%name) // &
            ':{"last":' // real_string(profile%metrics(i)%last) // &
            ',"max":' // real_string(profile%metrics(i)%max) // '}'
      end do
      write(unit,'(a)',iostat=io_status) line // '},"scf_history":['
      if (io_status/=0) return
      do i=1,profile%used
         associate(r=>profile%history(i))
            write(unit,'(a)',iostat=io_status) merge(',', ' ', i>1)//'{"step":'//int_string(int(r%step,int64))// &
               ',"energy":'//real_string(r%energy)//',"residual":'//real_string(r%residual)// &
               ',"elapsed_s":'//real_string(r%seconds)//',"converged":'//logical_string(r%converged)//'}'
         end associate
         if (io_status/=0) return
      end do
      write(unit, '(a)', iostat=io_status) ']}'
      if (present(written)) written = io_status == 0
   end subroutine profile_write

   integer function section_index(profile, label) result(index)
      type(profile_context), intent(inout) :: profile
      character(len=*), intent(in) :: label
      integer :: i, n
      if (allocated(profile%sections)) then
         do i = 1, size(profile%sections)
            if (profile%sections(i)%name == label) then
               index = i
               return
            end if
         end do
         n = size(profile%sections)
      else
         n = 0
      end if
      call grow_sections(profile, n+1)
      index = n+1
      profile%sections(index)%name = label
   end function section_index

   integer function counter_index(profile, label) result(index)
      type(profile_context), intent(inout) :: profile
      character(len=*), intent(in) :: label
      integer :: i, n
      if (allocated(profile%counters)) then
         do i = 1, size(profile%counters)
            if (profile%counters(i)%name == label) then
               index = i
               return
            end if
         end do
         n = size(profile%counters)
      else
         n = 0
      end if
      call grow_counters(profile, n+1)
      index = n+1
      profile%counters(index)%name = label
   end function counter_index

   integer function metric_index(profile, label) result(index)
      type(profile_context), intent(inout) :: profile
      character(len=*), intent(in) :: label
      integer :: i, n
      if (allocated(profile%metrics)) then
         do i = 1, size(profile%metrics)
            if (profile%metrics(i)%name == label) then
               index = i
               return
            end if
         end do
         n = size(profile%metrics)
      else
         n = 0
      end if
      call grow_metrics(profile, n+1)
      index = n+1
      profile%metrics(index)%name = label
   end function metric_index

   subroutine ensure_frames(profile, n)
      type(profile_context), intent(inout) :: profile
      integer, intent(in) :: n
      type(profile_frame), allocatable :: tmp(:)
      integer :: old
      if (allocated(profile%frames)) then
         if (size(profile%frames) >= n) return
         old = size(profile%frames)
         allocate(tmp(max(n, 2*old)))
         tmp(:old) = profile%frames
         call move_alloc(tmp, profile%frames)
      else
         allocate(profile%frames(max(n, 4)))
      end if
   end subroutine ensure_frames

   subroutine grow_sections(profile, n)
      type(profile_context), intent(inout) :: profile
      integer, intent(in) :: n
      type(profile_section), allocatable :: tmp(:)
      integer :: old
      if (allocated(profile%sections)) then
         old = size(profile%sections)
         allocate(tmp(n))
         tmp(:old) = profile%sections
         call move_alloc(tmp, profile%sections)
      else
         allocate(profile%sections(n))
      end if
   end subroutine grow_sections

   subroutine grow_counters(profile, n)
      type(profile_context), intent(inout) :: profile
      integer, intent(in) :: n
      type(profile_counter), allocatable :: tmp(:)
      integer :: old
      if (allocated(profile%counters)) then
         old = size(profile%counters)
         allocate(tmp(n))
         tmp(:old) = profile%counters
         call move_alloc(tmp, profile%counters)
      else
         allocate(profile%counters(n))
      end if
   end subroutine grow_counters

   subroutine grow_metrics(profile, n)
      type(profile_context), intent(inout) :: profile
      integer, intent(in) :: n
      type(profile_metric_value), allocatable :: tmp(:)
      integer :: old
      if (allocated(profile%metrics)) then
         old = size(profile%metrics)
         allocate(tmp(n))
         tmp(:old) = profile%metrics
         call move_alloc(tmp, profile%metrics)
      else
         allocate(profile%metrics(n))
      end if
   end subroutine grow_metrics

   integer function find_frame(profile, token) result(index)
      type(profile_context), intent(in) :: profile
      integer(int64), intent(in) :: token
      integer :: i
      index = 0
      do i = profile%depth, 1, -1
         if (profile%frames(i)%token == token) then
            index = i
            return
         end if
      end do
   end function find_frame

   integer function section_count(profile) result(n)
      type(profile_context), intent(in) :: profile
      n = 0
      if (allocated(profile%sections)) n = size(profile%sections)
   end function section_count

   integer function counter_count(profile) result(n)
      type(profile_context), intent(in) :: profile
      n = 0
      if (allocated(profile%counters)) n = size(profile%counters)
   end function counter_count

   integer function metric_count(profile) result(n)
      type(profile_context), intent(in) :: profile
      n = 0
      if (allocated(profile%metrics)) n = size(profile%metrics)
   end function metric_count

   function json_string(text) result(json)
      character(len=*), intent(in) :: text
      character(len=:), allocatable :: json
      character(len=1) :: ch
      integer :: i, code
      json = '"'
      do i = 1, len(text)
         ch = text(i:i)
         code = iachar(ch)
         select case (code)
         case (34)
            json = json // '\"'
         case (92)
            json = json // '\\'
         case (8)
            json = json // '\b'
         case (9)
            json = json // '\t'
         case (10)
            json = json // '\n'
         case (12)
            json = json // '\f'
         case (13)
            json = json // '\r'
         case (0:7, 11, 14:31)
            json = json // '\u00' // hex_digit(code/16) // hex_digit(mod(code,16))
         case default
            json = json // ch
         end select
      end do
      json = json // '"'
   end function json_string

   function hex_digit(value) result(digit)
      integer, intent(in) :: value
      character(len=1) :: digit
      character(len=16), parameter :: hex = '0123456789abcdef'
      digit = hex(value+1:value+1)
   end function hex_digit

   function logical_string(value) result(text)
      logical, intent(in) :: value
      character(len=:), allocatable :: text
      if (value) then
         text = 'true'
      else
         text = 'false'
      end if
   end function logical_string

   function int_string(value) result(text)
      integer(int64), intent(in) :: value
      character(len=:), allocatable :: text
      character(len=32) :: buffer
      write(buffer, '(i0)') value
      text = trim(buffer)
   end function int_string

   function real_string(value) result(text)
      real(wp), intent(in) :: value
      character(len=:), allocatable :: text
      character(len=48) :: buffer
      if (.not.ieee_is_finite(value)) then
         text='null'; return
      end if
      write(buffer, '(es24.16e3)') value
      text = trim(adjustl(buffer))
   end function real_string

end module xtb_gxtb_profile
