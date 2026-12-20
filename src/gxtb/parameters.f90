! SPDX-License-Identifier: LGPL-3.0-or-later
!> Element data for g-xTB 2.0.1 (Froitzheim et al., doi:10.26434/chemrxiv-2025-bjxvt).
!> Based on axtb's model::element_shells and basis::qeff_weights/qeff_h0_weights.
!> The atomic number is NOT a GFN parameter index. See README.md for conventions.
module xtb_gxtb_parameters
   use xtb_mctc_accuracy, only : wp
   use xtb_type_environment, only : TEnvironment
   use xtb_gxtb_v201, only : nshell, ref_occ, h0_exp_scale, h0_k0_scale, h0_k2_scale, h0_k3_scale
   use xtb_gxtb_basis_data, only : qv_weights, first_shell, first_primitive, angular, alpha, c0, c1
   implicit none
   private
   public :: gxtb_element, gxtb_shell, get_gxtb_element
   character(*), parameter, public :: gxtb_method = 'gxtb-v2.0.1'
   integer, parameter, public :: gxtb_max_z = size(nshell)
   integer, parameter, public :: gxtb_max_shells = maxval(nshell)
   integer, parameter, public :: gxtb_max_prim = maxval(first_primitive(2:) - first_primitive(:size(angular)))

   !> Unnormalised q-vSZP contraction: c0 + q_eff*c1. Alpha in bohr^-2;
   !> H0 uses alpha*h0_scale. Occupations are electron counts, not integers.
   type :: gxtb_shell
      integer :: l = 0, nprim = 0
      real(wp) :: occupation = 0.0_wp, h0_scale = 0.0_wp
      real(wp) :: alpha(gxtb_max_prim) = 0.0_wp
      real(wp) :: c0(gxtb_max_prim) = 0.0_wp
      real(wp) :: c1(gxtb_max_prim) = 0.0_wp
   end type

   !> One atom's basis layout, with dimensionless effective-charge weights
   !> (linear, quadratic, sqrt-CN, q*CN). Only shells 1:nshell are active.
   type :: gxtb_element
      integer :: z = 0, nshell = 0, nao = 0
      real(wp) :: scf_weights(4) = 0.0_wp, h0_weights(4) = 0.0_wp
      type(gxtb_shell) :: shell(gxtb_max_shells)
   end type

contains

!> Load the active shells for nuclear charge Z, in the 2.0.1 reference order.
!> Reject unsupported elements before indexing any parameter array.
subroutine get_gxtb_element(env, z, element)
   type(TEnvironment), intent(inout) :: env
   integer, intent(in) :: z
   type(gxtb_element), intent(out) :: element
   integer :: i, s, lo, hi, n

   if (z < 1 .or. z > gxtb_max_z) then
      call env%error('g-xTB 2.0.1 requires elements H through Lr (Z=1..103)', 'get_gxtb_element')
      return
   end if
   element%z = z
   element%nshell = nshell(z)
   ! Source k is ordered (CN, q^2, q*CN), not (q^2, CN, q*CN).
   element%scf_weights = [1.0_wp, qv_weights(2,z), qv_weights(1,z), qv_weights(3,z)]
   element%h0_weights = element%scf_weights * [h0_k0_scale(z), 1.0_wp, h0_k2_scale(z), h0_k3_scale(z)]
   do i = 1, element%nshell
      s = first_shell(z) + i - 1
      lo = first_primitive(s)
      hi = first_primitive(s+1) - 1
      n = hi - lo + 1
      associate(sh => element%shell(i))
         sh%l = angular(s)
         sh%nprim = n
         sh%occupation = ref_occ(i,z)
         sh%h0_scale = h0_exp_scale(i,z)
         sh%alpha(:n) = alpha(lo:hi)
         sh%c0(:n) = c0(lo:hi)
         sh%c1(:n) = c1(lo:hi)
         element%nao = element%nao + 2*sh%l + 1
      end associate
   end do
end subroutine get_gxtb_element
end module xtb_gxtb_parameters
