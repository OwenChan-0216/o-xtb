# Compiled-in tables: no external program, parameter file or generator at build time.
set(dir "${CMAKE_CURRENT_SOURCE_DIR}")
list(APPEND srcs
  "${dir}/v201.f90"
  "${dir}/shared.f90"
  "${dir}/basis_data.f90"
  "${dir}/d4_data.f90"
  "${dir}/parameters.f90"
  "${dir}/basis.f90"
  "${dir}/integrals.f90"
  "${dir}/matrices.f90"
  "${dir}/geometry.f90"
)
set(srcs ${srcs} PARENT_SCOPE)
