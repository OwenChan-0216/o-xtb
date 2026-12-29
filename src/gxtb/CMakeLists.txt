# Compiled-in tables: no external program, parameter file or generator at build time.
set(dir "${CMAKE_CURRENT_SOURCE_DIR}")
list(APPEND srcs
  "${dir}/profile.f90"
  "${dir}/v201.f90"
  "${dir}/shared.f90"
  "${dir}/basis_data.f90"
  "${dir}/d4_data.f90"
  "${dir}/parameters.f90"
  "${dir}/basis.f90"
  "${dir}/integrals.f90"
  "${dir}/matrices.f90"
  "${dir}/geometry.f90"
  "${dir}/electrostatics.f90"
  "${dir}/h0.f90"
  "${dir}/exchange.f90"
  "${dir}/revd4.f90"
  "${dir}/fixed.f90"
  "${dir}/scf.f90"
  "${dir}/response.f90"
  "${dir}/gradient.f90"
  "${dir}/tangent.f90"
  "${dir}/response_hessian.f90"
  "${dir}/explicit.f90"
  "${dir}/dipole_response.f90"
  "${dir}/analytic_hessian.f90"
  "${dir}/calculator.f90"
)
set(srcs ${srcs} PARENT_SCOPE)
