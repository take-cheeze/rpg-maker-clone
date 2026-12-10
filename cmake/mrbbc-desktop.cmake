# RPGMAKER_MRBBC: the `mruby` target as the RPG2000/2003 closed world on nfcxx's
# mrbbc runtime (scripts/mrbbc/desktop.rb) instead of mruby's rake build. The
# sources that include <mruby.h> compile against mruby_compat's headers and the
# presym table desktop.rb writes.
set(MRBBC_DESKTOP_DIR "${CMAKE_CURRENT_BINARY_DIR}/mrbbc")
set(MRBBC_RUNTIME_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/3rd/nfcxx/tests/mrbbc/runtime")
set(MRBBC_LIBMRUBY "${MRBBC_DESKTOP_DIR}/libmruby.a")
file(MAKE_DIRECTORY "${MRBBC_DESKTOP_DIR}/work/gen")

find_program(RUBY_EXECUTABLE ruby REQUIRED)
file(
  GLOB_RECURSE
  mrbbc_desktop_inputs
  CONFIGURE_DEPENDS
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-rgss/mrblib/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-rgss/src/*
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-lcf/mrblib/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-lcf/src/*
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-rpg2k/mrblib/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-rpg2k/src/*
  ${MRBBC_RUNTIME_DIR}/*.c
  ${MRBBC_RUNTIME_DIR}/*.h
  ${MRBBC_RUNTIME_DIR}/mruby_compat/*
  ${CMAKE_CURRENT_SOURCE_DIR}/3rd/nfcxx/tools/mrbbc/*)
# The presym table is an output too: the app's sources include it, and ninja
# must see it change before it decides they are up to date.
add_custom_command(
  OUTPUT "${MRBBC_LIBMRUBY}" "${MRBBC_DESKTOP_DIR}/work/gen/nfcx_presym.h"
  COMMAND
    ${RUBY_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/scripts/mrbbc/desktop.rb
    "${MRBBC_DESKTOP_DIR}"
  DEPENDS ${mrbbc_desktop_inputs}
          ${CMAKE_CURRENT_SOURCE_DIR}/scripts/mrbbc/desktop.rb
  WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}
  COMMENT "Lowering the RPG2000/2003 world with mrbbc and building its runtime"
  VERBATIM)
add_custom_target(mruby_build DEPENDS "${MRBBC_LIBMRUBY}")

add_library(mruby STATIC IMPORTED)
set_target_properties(mruby PROPERTIES IMPORTED_LOCATION "${MRBBC_LIBMRUBY}")
target_include_directories(
  mruby INTERFACE "${MRBBC_DESKTOP_DIR}/work/gen"
                  "${MRBBC_RUNTIME_DIR}/mruby_compat" "${MRBBC_RUNTIME_DIR}")
target_compile_definitions(
  mruby INTERFACE MRBBC_VALUE=8 MRBBC_GC_CONSERVATIVE=1 RPGMAKER_MRBBC=1)
find_package(PkgConfig REQUIRED)
pkg_check_modules(MRBBC_UV REQUIRED IMPORTED_TARGET libuv)
target_link_libraries(mruby INTERFACE PkgConfig::MRBBC_UV)
add_dependencies(mruby mruby_build)
