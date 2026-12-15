# Standalone pspdev CMake project for the PSP EBOOT -- HAL bring-up.
#
# This is additive to and independent of the desktop CMake build at the repo
# root: it is a separate project rooted here, mirroring how platformio.ini keeps
# the Wio firmware separate. Building it does not touch the desktop/wasm builds,
# and vice versa. See app/psp/README.md.
#
# It requires the pspdev toolchain (https://github.com/pspdev/pspdev), which
# provides psp-gcc and the CMake toolchain file plus the create_pbp_file macro.
# Configure with psp-cmake (or plain cmake with
# -DCMAKE_TOOLCHAIN_FILE=$PSPDEV/psp/share/pspdev.cmake) and build; the exact
# commands are in app/psp/README.md. The build produces build-psp/EBOOT.PBP.

cmake_minimum_required(VERSION 3.13)

project(rpg2k_psp C CXX ASM)

# Pin the optimisation level. CMake initialises CMAKE_BUILD_TYPE from the
# environment variable of the same name, and this repo's nix devshell exports
# CMAKE_BUILD_TYPE=RelWithDebInfo -- so a local build inside `nix develop` got
# -O2 -g -DNDEBUG while the `psp` CI job, which runs in a bare pspdev container
# with no such variable, got an empty build type and therefore no optimisation
# flags at all. Two different builds of the same commit, neither declared
# anywhere, which is how an optimisation-dependent failure went unnoticed.
#
# MinSizeRel (-Os -DNDEBUG) is the right default for this target: the whole
# EBOOT is loaded into the console's ~24 MB at launch, so every byte of .text is
# live RAM, and -Os buys 373 KB against Debug and 118 KB against -O2 here
# (2095840 / 2477972 / 2217032 bytes of .text respectively), with no behavioural
# difference measured -- all three reach RPG2K_PSP_GAME_START and hold a
# RPG2K_PSP_BRINGUP heartbeat.
#
# This was pinned to Debug for a while because -O2 halted on an assert. That
# turned out not to be an optimisation bug at all: bug 11 in app/psp/README.md,
# psp-fixup-imports not repointing tail-call `j` instructions. Optimisation
# simply emits more tail calls, so it hit more mis-dispatched stubs. With the
# fix, -O2 and -Os both boot cleanly.
#
# Override deliberately with -DRPG2K_PSP_BUILD_TYPE=<type>; setting
# CMAKE_BUILD_TYPE directly (or via the environment) is intentionally ignored,
# since that ambient behaviour is the bug this pin exists to prevent.
set(RPG2K_PSP_BUILD_TYPE
    "MinSizeRel"
    CACHE STRING "Optimisation level for the PSP EBOOT")
set(CMAKE_BUILD_TYPE
    "${RPG2K_PSP_BUILD_TYPE}"
    CACHE STRING "" FORCE)

set(REPO_ROOT ${CMAKE_CURRENT_SOURCE_DIR}/../..)

# create_pbp_file's POST_BUILD chain runs "$ENV{PSPDEV}/bin/psp-fixup-imports"
# over the freshly linked ELF (see $PSPDEV/psp/share/CreatePBP.cmake). That tool
# has to be the JAL-relocation-aware build scripts/build/psp_fixup_imports.bash
# produces, not pspdev's stock one: the stock tool assumes every call site
# referencing a given PSP module is already physically contiguous in the linked
# binary's import metadata, which main.cxx's own ordinary control flow does not
# satisfy, and when it isn't it silently assigns some imports to the wrong
# module and still exits 0.
#
# Nothing downstream notices. The EBOOT links, packs, and boots far enough to
# print RPG2K_PSP_BOOT, but SysMemUserForUser ends up overlapping
# ThreadManForUser's stub table, which strands sceKernelAllocPartitionMemory and
# sceKernelGetBlockHeadAddr unbound -- so _sbrk never gets a heap, the first
# real malloc() never returns, and user_main deadlocks before the frame loop
# starts. That is indistinguishable at a glance from linking pspkernel's
# ForKernel stubs (see the target_link_libraries comment below), which is
# exactly why this is worth catching here instead of in a headless emulator run.
#
# Checked up here rather than beside create_pbp_file at the bottom so a stock
# toolchain fails in seconds, not after configuring uni-algo and mruby.
#
# Detected by a format string only the patched tool carries: it is built from
# pspdev's own pinned pspsdk source, so nothing else about the binary
# (timestamp, size, --help output) reliably separates the two.
set(FIXUP_IMPORTS "$ENV{PSPDEV}/bin/psp-fixup-imports")
if(NOT EXISTS "${FIXUP_IMPORTS}")
  message(
    FATAL_ERROR
      "psp-fixup-imports not found at \"${FIXUP_IMPORTS}\" -- PSPDEV must "
      "point at the pspdev installation this build links against.")
endif()
# Re-run configure (and so this check) whenever the tool itself is replaced;
# installing the patched build is not a source change, so nothing else here
# would notice it had happened.
set_property(
  DIRECTORY
  APPEND
  PROPERTY CMAKE_CONFIGURE_DEPENDS "${FIXUP_IMPORTS}")
# REPO_ROOT is spelled relative to this directory, so normalise it before it
# goes into a message a reader is meant to paste into a shell.
get_filename_component(REPO_ROOT_ABS "${REPO_ROOT}" ABSOLUTE)
file(
  STRINGS "${FIXUP_IMPORTS}" FIXUP_IMPORTS_PATCHED
  REGEX "Repointed .* jal instruction"
  LIMIT_COUNT 1)
if(NOT FIXUP_IMPORTS_PATCHED)
  message(
    FATAL_ERROR
      "\"${FIXUP_IMPORTS}\" is pspdev's stock psp-fixup-imports. Building "
      "against it produces an EBOOT whose PSP imports resolve to the wrong "
      "modules -- it will boot far enough to look fine and then hang. Install "
      "the patched build over it first:\n"
      "    bash ${REPO_ROOT_ABS}/scripts/build/psp_fixup_imports.bash\n"
      "then force a relink (rm ${CMAKE_CURRENT_BINARY_DIR}/rpg2k_psp), since "
      "replacing the tool does not by itself make anything rebuild. See "
      "the take-cheeze/pspsdk fork pin (docs/patch-fork-tracking.md).")
endif()

# pspsdk static libraries are built without gp-relative small-data addressing;
# every object linked with them (uni-algo, mruby and our own) must match, so
# force -G0 at directory scope before any of them are added.
add_compile_options(-G0)

# mruby-rgss and mruby-lcf both link uni-algo (Unicode normalisation / CP932
# conversion). Binary dir "3rd/uni-algo": the psp mruby cross-build below (via
# rake, a separate build system from this CMake project) links against
# mruby-rgss's own linker.library_paths, which -- matching the root
# CMakeLists.txt's layout -- expects the archive at
# "${PROJECT_BUILD_DIR}/3rd/uni-algo".
add_subdirectory(${REPO_ROOT}/3rd/uni-algo 3rd/uni-algo EXCLUDE_FROM_ALL)
# Drop the Unicode tables for the uni-algo modules nothing here calls. On the
# PSP this is live RAM, not just image size: every PT_LOAD segment of the EBOOT
# is mapped into the console's ~24 MB at launch. See cmake/uni-algo-trim.cmake.
include(${REPO_ROOT}/cmake/uni-algo-trim.cmake)
rpg2k_trim_uni_algo()

# RPG2K_PSP_MRBBC: libmruby.a is nfcxx's mrbbc runtime with the RPG2k closed
# world (scripts/psp/mrbbc_mruby.rb) instead of the mruby VM below. Only RPG2k
# runs on it: main.cxx reports an XP / VX project as unsupported.
option(RPG2K_PSP_MRBBC "Link the mrbbc runtime instead of the mruby VM" ON)
if(RPG2K_PSP_MRBBC)
  set(MRBBC_PSP_DIR "${CMAKE_CURRENT_BINARY_DIR}/mrbbc")
  set(MRBBC_RUNTIME_DIR "${REPO_ROOT}/3rd/nfcxx/tests/mrbbc/runtime")
  set(MRBBC_LIBMRUBY "${MRBBC_PSP_DIR}/libmruby.a")
  find_program(RUBY_EXECUTABLE ruby REQUIRED)
  file(
    GLOB_RECURSE
    mrbbc_psp_inputs
    CONFIGURE_DEPENDS
    ${REPO_ROOT}/mruby-rgss/mrblib/*.rb
    ${REPO_ROOT}/mruby-rgss/src/*
    ${REPO_ROOT}/mruby-lcf/mrblib/*.rb
    ${REPO_ROOT}/mruby-lcf/mrblib_rom/*.rb
    ${REPO_ROOT}/mruby-lcf/src/*
    ${REPO_ROOT}/mruby-rpg2k/mrblib/*.rb
    ${REPO_ROOT}/mruby-rpg2k/mrblib_limited/*.rb
    ${REPO_ROOT}/mruby-rpg2k/src/*
    ${REPO_ROOT}/scripts/mrbbc/mrblib/*.rb
    ${MRBBC_RUNTIME_DIR}/*.c
    ${MRBBC_RUNTIME_DIR}/*.h
    ${MRBBC_RUNTIME_DIR}/mruby_compat/*
    ${REPO_ROOT}/3rd/nfcxx/tools/mrbbc/*)
  # The presym table is an output too: main.cxx includes it.
  add_custom_command(
    OUTPUT "${MRBBC_LIBMRUBY}" "${MRBBC_PSP_DIR}/gen/nfcx_presym.h"
    COMMAND ${RUBY_EXECUTABLE} ${REPO_ROOT}/scripts/psp/mrbbc_mruby.rb
            "${MRBBC_PSP_DIR}"
    DEPENDS ${mrbbc_psp_inputs} ${REPO_ROOT}/scripts/psp/mrbbc_mruby.rb
    WORKING_DIRECTORY ${REPO_ROOT}
    COMMENT "Lowering the RPG2k world with mrbbc and building its runtime"
    VERBATIM)
  add_custom_target(mruby_build DEPENDS "${MRBBC_LIBMRUBY}")
  add_library(mruby INTERFACE)
  target_link_libraries(mruby INTERFACE "${MRBBC_LIBMRUBY}")
  target_include_directories(
    mruby INTERFACE "${MRBBC_PSP_DIR}/gen" "${MRBBC_RUNTIME_DIR}/mruby_compat"
                    "${MRBBC_RUNTIME_DIR}")
  target_compile_definitions(
    mruby INTERFACE MRBBC_VALUE=4 MRBBC_GC_CONSERVATIVE=1 MRBBC_COMPAT_INT32=1
                    RPGMAKER_MRBBC=1)
  add_dependencies(mruby mruby_build)
else()
  # Build libmruby.a for the psp target via mruby's own rake-based build system
  # (build_config.rb's `psp` MRuby::CrossBuild), the same way the root
  # CMakeLists.txt does for the desktop/wasm builds -- factored into
  # cmake/build-mruby.cmake since both drive the same rake invocation with only
  # the target name, gem list and a few extra rake options differing.
  #
  # Unlike the root build, no native `mrbc`-producing host build needs its own
  # CC/CXX override here: build_config.rb's psp block hardcodes psp-gcc/psp-g++
  # directly (conf.cc.command = 'psp-gcc', ...), and the host build alongside it
  # (which still produces mrbc) uses the ambient CC/CXX -- ordinary host
  # compilers, since this CMake project's own C/CXX compiler *is* the psp
  # cross-compiler (set via the pspdev toolchain file), not a host one.
  include(${REPO_ROOT}/cmake/build-mruby.cmake)
  rpg2k_add_mruby(
    TARGET_NAME
    psp
    REPO_ROOT
    ${REPO_ROOT}
    PROJECT_BUILD_DIR
    ${CMAKE_CURRENT_BINARY_DIR}
    # Mirrors the root CMakeLists.txt's gem list, trimmed to what
    # build_config.rb's psp cross-build actually pulls in (rpg_maker_gems with
    # include_mvjs: false -- no mruby-mvjs/quickjs on this target).
    GEMS
    mruby-rgss
    mruby-lcf
    mruby-rpg2k
    mruby-rpgxp
    mruby-rpgvx
    mruby-wolf
    # The RPGMAKER_BC2CPP=1-only compiled gems (build_config.rb adds them to the
    # closed-world psp/wio/maix builds). Listed so an edit to one (its
    # src/register.cxx, generated from compiled_gems.yml) re-runs rake on a
    # plain incremental `cmake --build`.
    mruby-lcf-compiled
    mruby-rpg2k-compiled
    mruby-rgss-compiled
    mruby-core-compiled
    MRB_OPTS
    MRUBY_TARGET=psp)
endif()

# The bring-up HAL (mruby-rgss/src/psp.cxx) comes from libmruby.a -- the psp
# cross-build compiles it as part of the mruby-rgss gem, self-guarded on
# PSP_BUILD the same way it always was. Compiling it here directly too, as the
# earlier HAL-only bring-up did, would double-define every symbol in it
# (psp_display_create, psp_input_scan, ...) once both this executable and
# libmruby.a define them.
add_executable(rpg2k_psp main.cxx psp_missing_syscalls.c)

target_compile_definitions(rpg2k_psp PRIVATE PSP_BUILD)
target_include_directories(rpg2k_psp PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}
                                             ${REPO_ROOT}/include)

# No pspkernel: its libc-named stubs (memcpy, strlen, printf, ...) import
# SysclibForKernel/StdioForKernel, which real firmware refuses to resolve for a
# user-mode EBOOT (boot fails with 8002013C); PPSSPP does not check this.
target_link_libraries(
  rpg2k_psp
  mruby
  uni-algo::uni-algo
  pspdisplay
  pspge
  pspctrl
  pspdebug
  pspaudio
  m
  stdc++
  pspuser)

# Wrap the ELF into an EBOOT.PBP the PSP can run. create_pbp_file comes from the
# pspdev CMake toolchain; fail loudly if the project was configured without it.
if(NOT COMMAND create_pbp_file)
  message(
    FATAL_ERROR
      "create_pbp_file not found -- configure with the pspdev toolchain: "
      "-DCMAKE_TOOLCHAIN_FILE=$PSPDEV/psp/share/pspdev.cmake")
endif()

create_pbp_file(
  TARGET
  rpg2k_psp
  ICON_PATH
  ${CMAKE_CURRENT_SOURCE_DIR}/../../assets/psp/icon0.png
  BACKGROUND_PATH
  NULL
  PREVIEW_PATH
  NULL
  TITLE
  "rpg2k PSP bring-up")
