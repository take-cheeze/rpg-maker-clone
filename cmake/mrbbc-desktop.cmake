# The `mruby` target is nfcxx's mrbbc runtime under the RPG2000/2003, MV/MZ,
# U2U, WOLF RPG Editor and Ren'Py closed world and the XP / VX engine
# (scripts/mrbbc/desktop.rb). The sources that include <mruby.h> compile against
# mruby_compat's headers and the presym table desktop.rb writes. Under
# Emscripten it is the browser's archive, built with emcc, and the XP / VX
# compiler a second wasm module (desktop.rb's RPGMAKER_MRBBC_TARGET).
set(MRBBC_DESKTOP_DIR "${CMAKE_CURRENT_BINARY_DIR}/mrbbc")
set(MRBBC_RUNTIME_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/3rd/nfcxx/tests/mrbbc/runtime")
set(MRBBC_LIBMRUBY "${MRBBC_DESKTOP_DIR}/libmruby.a")
file(MAKE_DIRECTORY "${MRBBC_DESKTOP_DIR}/work/gen")

find_program(RUBY_EXECUTABLE ruby REQUIRED)
# mruby-mvjs's Effekseer renderer, when the top level built Effekseer. Not on
# Android, where mvgl.cxx has no GL context to draw it in.
set(MRBBC_MVJS_EFFEKSEER 0)
if(EFFEKSEER_LIBS AND NOT ANDROID)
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
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-nscr/mrblib/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-nscr/src/*
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-wolf/src/*
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-dante98/mrblib/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-dante98/src/*
  ${CMAKE_CURRENT_SOURCE_DIR}/3rd/opendt/src/*.h
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-renpy/mrblib/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-renpy/mrblib_mrbbc/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-rpgxp/mrblib/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-rpgxp/mrblib_mrbbc/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/mruby-rpgvx/mrblib/*.rb
  ${CMAKE_CURRENT_SOURCE_DIR}/scripts/mrbbc/xp_world.cxx
  ${CMAKE_CURRENT_SOURCE_DIR}/scripts/mrbbc/lcf_modfn.cxx
  ${CMAKE_CURRENT_SOURCE_DIR}/scripts/mrbbc/include/nfcx_modfn_shims.h
  ${CMAKE_CURRENT_SOURCE_DIR}/3rd/nfcxx/lib/ast/rb/*
  ${CMAKE_CURRENT_SOURCE_DIR}/3rd/nfcxx/lib/ast/*.cpp
  ${CMAKE_CURRENT_SOURCE_DIR}/3rd/nfcxx/lib/ast/*.hpp
  ${RPGMAKER_NFCAST_JS_DIR}/*
  ${MRBBC_RUNTIME_DIR}/*.c
  ${MRBBC_RUNTIME_DIR}/*.h
  ${MRBBC_RUNTIME_DIR}/mruby_compat/*
  ${CMAKE_CURRENT_SOURCE_DIR}/3rd/nfcxx/tools/mrbbc/*)
# Android: the archive and the XP tools are built with the NDK's compilers (the
# lowerer that runs here with the build machine's), the I/O on POSIX calls (no
# libuv there). The tools are packaged as native libraries, the only files an
# app gets installed executable (RpgMakerCloneActivity sets their paths).
set(MRBBC_XP_TOOLS "${CMAKE_CURRENT_BINARY_DIR}/xp-tools")
set(MRBBC_CROSS_ENV "")
set(MRBBC_PACKAGE_TOOLS "")
if(ANDROID)
  if(NOT ANDROID_ABI STREQUAL "arm64-v8a")
    message(FATAL_ERROR "RPGMAKER_MRBBC on Android: arm64-v8a only")
  endif()
  set(MRBBC_XP_TOOLS "${MRBBC_DESKTOP_DIR}/xp-tools")
  # beside lib${PROJECT_NAME}.so, where Gradle collects the libraries
  set(mrbbc_lib_dir "${CMAKE_LIBRARY_OUTPUT_DIRECTORY}")
  if(NOT mrbbc_lib_dir)
    set(mrbbc_lib_dir "${CMAKE_CURRENT_BINARY_DIR}")
  endif()
  set(MRBBC_PACKAGE_TOOLS
      COMMAND
      ${CMAKE_COMMAND}
      -E
      copy
      "${MRBBC_XP_TOOLS}/mrbc_rb"
      "${mrbbc_lib_dir}/libmrbc_rb.so"
      COMMAND
      ${CMAKE_COMMAND}
      -E
      copy
      "${MRBBC_XP_TOOLS}/mrbbc_lower"
      "${mrbbc_lib_dir}/libmrbbc_lower.so")
  # -g0: the world's C with the toolchain's -g takes over 15 GB to compile
  set(mrbbc_target "--target=${CMAKE_C_COMPILER_TARGET} -fPIC")
  set(MRBBC_CROSS_ENV
      "CC=${CMAKE_C_COMPILER} ${mrbbc_target} ${CMAKE_C_FLAGS} -g0"
      "CXX=${CMAKE_CXX_COMPILER} ${mrbbc_target} ${CMAKE_CXX_FLAGS} -g0"
      "HOST_CXX=c++"
      "AR=${CMAKE_AR}"
      "OBJCOPY=${CMAKE_OBJCOPY}"
      "RPGMAKER_MRBBC_HOST_IO=posix"
      "XP_TOOLS_QBE_TARGET=arm64"
      "XP_TOOLS_LDFLAGS=-static-libstdc++")
elseif(EMSCRIPTEN)
  # The fibers' switch: JSPI (the page's own), or Asyncify for the page's second
  # build, which a browser without JSPI loads (src/shell.html).
  set(RPGMAKER_MRBBC_FIBERS
      "jspi"
      CACHE STRING "The browser build's fiber switch: jspi or asyncify")
  set_property(CACHE RPGMAKER_MRBBC_FIBERS PROPERTY STRINGS jspi asyncify)
  if(NOT RPGMAKER_MRBBC_FIBERS MATCHES "^(jspi|asyncify)$")
    message(FATAL_ERROR "RPGMAKER_MRBBC_FIBERS is jspi or asyncify, not "
                        "'${RPGMAKER_MRBBC_FIBERS}'")
  endif()
  # the lowerer runs here (HOST_CXX), the rest is emcc's
  set(MRBBC_CROSS_ENV
      "RPGMAKER_MRBBC_TARGET=emscripten" "CC=${CMAKE_C_COMPILER}"
      "CXX=${CMAKE_CXX_COMPILER}" "HOST_CXX=c++" "AR=${CMAKE_AR}"
      "RPGMAKER_MRBBC_FIBERS=${RPGMAKER_MRBBC_FIBERS}")
endif()
# The presym table is an output too: the app's sources include it, and ninja
# must see it change before it decides they are up to date.
add_custom_command(
  OUTPUT "${MRBBC_LIBMRUBY}" "${MRBBC_DESKTOP_DIR}/work/gen/nfcx_presym.h"
  COMMAND
    ${CMAKE_COMMAND} -E env ${MRBBC_CROSS_ENV}
    "RPGMAKER_XP_TOOLS=${MRBBC_XP_TOOLS}"
    "RPGMAKER_MVJS_EFFEKSEER=${MRBBC_MVJS_EFFEKSEER}"
    "RPGMAKER_NFCAST_JS_DIR=${RPGMAKER_NFCAST_JS_DIR}" ${RUBY_EXECUTABLE}
    ${CMAKE_CURRENT_SOURCE_DIR}/scripts/mrbbc/desktop.rb "${MRBBC_DESKTOP_DIR}"
    ${MRBBC_PACKAGE_TOOLS}
  DEPENDS ${mrbbc_desktop_inputs}
          ${CMAKE_CURRENT_SOURCE_DIR}/scripts/mrbbc/desktop.rb
          ${CMAKE_CURRENT_SOURCE_DIR}/scripts/mrbbc/world.rb
  WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}
  COMMENT "Lowering the engines with mrbbc and building their runtime"
  VERBATIM)
add_custom_target(mruby_build DEPENDS "${MRBBC_LIBMRUBY}")

add_library(mruby INTERFACE)
target_include_directories(
  mruby INTERFACE "${MRBBC_DESKTOP_DIR}/work/gen"
                  "${MRBBC_RUNTIME_DIR}/mruby_compat" "${MRBBC_RUNTIME_DIR}")
# MRBBC_SOURCE_POSITIONS: the runtime's frame records are those of a world
# lowered with source positions (scripts/mrbbc/desktop.rb)
if(EMSCRIPTEN)
  target_link_libraries(mruby INTERFACE "${MRBBC_LIBMRUBY}")
  # precise roots: wasm keeps locals off the stack a conservative scan reads
  target_compile_definitions(
    mruby INTERFACE MRBBC_VALUE=4 MRBBC_GC_CONSERVATIVE=0 RPGMAKER_MRBBC=1
                    MRBBC_SOURCE_POSITIONS=1)
  # The fibers switch with JSPI (the runtime's mrbrt_jspi.js), and the page runs
  # the game's start and frames as promising exports (src/mrbbc_page.js); or
  # with Asyncify, whose instrumented exports run them through.
  set(MRBBC_WASM_EXPORTS
      ",'_rpg_frame','_rpg_frame_stopped','_rpg_start_status'")
  if(RPGMAKER_MRBBC_FIBERS STREQUAL "asyncify")
    # Emscripten's own unwinds (a sleep) save every frame's locals too, and a
    # game's are deep: its buffer as large as a fiber's (mrbrt.c). Optimized for
    # size and without its debug information (the source map and the DWARF keep
    # the link from the full optimization): Asyncify's instrumentation would
    # otherwise take it past Cloudflare's 25 MiB a file.
    target_link_options(mruby INTERFACE "-sASYNCIFY"
                        "-sASYNCIFY_STACK_SIZE=1048576" "-Oz" "-g0")
  else()
    target_link_options(
      mruby INTERFACE "--js-library=${MRBBC_RUNTIME_DIR}/mrbrt_jspi.js"
      "--pre-js=${MRBBC_RUNTIME_DIR}/mrbrt_jspi_pre.js")
    string(
      APPEND
      MRBBC_WASM_EXPORTS
      ",'_mrbbc_jspi_fiber_start','_mrbbc_jspi_fiber_limits','_mrbbc_jspi_root_rest','__emscripten_stack_restore'"
    )
  endif()
  target_link_options(
    mruby INTERFACE "--pre-js=${CMAKE_CURRENT_SOURCE_DIR}/src/dll_host_page.js"
    "--pre-js=${CMAKE_CURRENT_SOURCE_DIR}/src/mrbbc_page.js")
else()
  # nfcast-rb finds the runtime's functions with dlsym: the archive is linked
  # whole, and its symbols exported
  target_link_libraries(
    mruby INTERFACE "-Wl,--whole-archive,${MRBBC_LIBMRUBY},--no-whole-archive"
                    ${CMAKE_DL_LIBS})
  # The archive calls into these libraries but is linked after them; GNU ld
  # takes archives left to right, so name them again behind it (mold needs no
  # help). The -Wl, spelling keeps CMake from dropping them as duplicates.
  set(MRBBC_RESCAN_LIBS "-Wl,$<TARGET_FILE:uni-algo::uni-algo>"
                        "-Wl,$<TARGET_FILE:opendt>")
  foreach(lib IN LISTS EFFEKSEER_LIBS)
    list(APPEND MRBBC_RESCAN_LIBS "-Wl,$<TARGET_FILE:${lib}>")
  endforeach()
  # The GL libraries Effekseer needs follow it too (as-needed drops them
  # earlier); pkg-config targets are left alone, the nix build links with mold.
  foreach(lib IN LISTS GL_LIBS)
    if(NOT TARGET ${lib})
      list(APPEND MRBBC_RESCAN_LIBS "-Wl,${lib}")
    endif()
  endforeach()
  target_link_libraries(mruby INTERFACE ${MRBBC_RESCAN_LIBS})
  target_compile_definitions(
    mruby INTERFACE MRBBC_VALUE=8 MRBBC_GC_CONSERVATIVE=1 RPGMAKER_MRBBC=1
                    MRBBC_SOURCE_POSITIONS=1)
  # Android's is a shared library, whose symbols are exported already
  if(NOT ANDROID)
    target_link_options(mruby INTERFACE -rdynamic)
    find_package(PkgConfig REQUIRED)
    pkg_check_modules(MRBBC_UV REQUIRED IMPORTED_TARGET libuv)
    target_link_libraries(mruby INTERFACE PkgConfig::MRBBC_UV)
  endif()
endif()
add_dependencies(mruby mruby_build)
