# RPGMAKER_MRBBC: the `mruby` target as the RPG2000/2003, MV/MZ, U2U, WOLF RPG
# Editor and Ren'Py closed world on nfcxx's mrbbc runtime
# (scripts/mrbbc/desktop.rb) instead of mruby's rake build. The sources that
# include <mruby.h> compile against mruby_compat's headers and the presym table
# desktop.rb writes.
set(MRBBC_DESKTOP_DIR "${CMAKE_CURRENT_BINARY_DIR}/mrbbc")
set(MRBBC_RUNTIME_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/3rd/nfcxx/tests/mrbbc/runtime")
set(MRBBC_LIBMRUBY "${MRBBC_DESKTOP_DIR}/libmruby.a")
file(MAKE_DIRECTORY "${MRBBC_DESKTOP_DIR}/work/gen")

find_program(RUBY_EXECUTABLE ruby REQUIRED)
# mruby-mvjs's Effekseer renderer, when the top level built Effekseer
set(MRBBC_MVJS_EFFEKSEER 0)
if(EFFEKSEER_LIBS)
  set(MRBBC_MVJS_EFFEKSEER 1)
endif()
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
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-mvjs/mrblib/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-mvjs/src/*
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-rpgu2u/mrblib/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-wolf/mrblib/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-wolf/src/*
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-renpy/mrblib/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-renpy/mrblib_mrbbc/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-rpgxp/mrblib/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-rpgxp/mrblib_mrbbc/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-rpgvx/mrblib/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/scripts/mrbbc/xp_world.cxx
  ${CMAKE_CURRENT_SOURCE_DIR}/3rd/nfcxx/lib/ast/rb/*
  ${MRBBC_RUNTIME_DIR}/*.c
  ${MRBBC_RUNTIME_DIR}/*.h
  ${MRBBC_RUNTIME_DIR}/mruby_compat/*
  ${CMAKE_CURRENT_SOURCE_DIR}/3rd/nfcxx/tools/mrbbc/*)
# The presym table is an output too: the app's sources include it, and ninja
# must see it change before it decides they are up to date.
add_custom_command(
  OUTPUT "${MRBBC_LIBMRUBY}" "${MRBBC_DESKTOP_DIR}/work/gen/nfcx_presym.h"
  COMMAND
    ${CMAKE_COMMAND} -E env
    "RPGMAKER_MRBBC_ENGINE=$<IF:$<BOOL:${RPGMAKER_MRBBC_XP}>,xp,rpg2k>"
    "RPGMAKER_XP_TOOLS=${CMAKE_CURRENT_BINARY_DIR}/xp-tools"
    "RPGMAKER_MVJS_EFFEKSEER=${MRBBC_MVJS_EFFEKSEER}" ${RUBY_EXECUTABLE}
    ${CMAKE_CURRENT_SOURCE_DIR}/scripts/mrbbc/desktop.rb "${MRBBC_DESKTOP_DIR}"
  DEPENDS ${mrbbc_desktop_inputs}
          ${CMAKE_CURRENT_SOURCE_DIR}/scripts/mrbbc/desktop.rb
  WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}
  COMMENT
    "Lowering the RPG2000/2003, MV/MZ, U2U and WOLF world with mrbbc and building its runtime"
  VERBATIM)
add_custom_target(mruby_build DEPENDS "${MRBBC_LIBMRUBY}")

if(RPGMAKER_MRBBC_XP)
  # nfcast-rb finds the runtime's functions with dlsym: the archive is linked
  # whole, and its symbols exported
  add_library(mruby INTERFACE)
  target_compile_definitions(mruby INTERFACE RPGMAKER_MRBBC_XP=1)
  target_link_libraries(
    mruby INTERFACE "-Wl,--whole-archive,${MRBBC_LIBMRUBY},--no-whole-archive"
                    ${CMAKE_DL_LIBS})
  target_link_options(mruby INTERFACE -rdynamic)
else()
  add_library(mruby STATIC IMPORTED)
  set_target_properties(mruby PROPERTIES IMPORTED_LOCATION "${MRBBC_LIBMRUBY}")
endif()
target_include_directories(
  mruby INTERFACE "${MRBBC_DESKTOP_DIR}/work/gen"
                  "${MRBBC_RUNTIME_DIR}/mruby_compat" "${MRBBC_RUNTIME_DIR}")
target_compile_definitions(
  mruby INTERFACE MRBBC_VALUE=8 MRBBC_GC_CONSERVATIVE=1 RPGMAKER_MRBBC=1)
find_package(PkgConfig REQUIRED)
pkg_check_modules(MRBBC_UV REQUIRED IMPORTED_TARGET libuv)
target_link_libraries(mruby INTERFACE PkgConfig::MRBBC_UV)
add_dependencies(mruby mruby_build)
