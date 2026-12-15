#!/usr/bin/env bash
# Build the Maix Amigo (K210) mruby cross lib -- build_config.rb's `maix`
# MRuby::CrossBuild -- the PSP pipeline's exact analog (app/psp's EBOOT build
# drives its own `psp` cross-build the same way): a native host mruby first
# (producing mrbc, which compiles the target .rb sources to bytecode), then
# the riscv64 cross lib the PlatformIO firmware (app/maix, platformio.ini
# env:maix_amigo) links in a later slice. The bring-up firmware links neither
# libmruby nor any input bridge yet; this exists so the interpreter can be
# layered on next, and so CI breaks loudly the moment a patch or gem stops
# cross-compiling -- the same reason the `psp` job builds its EBOOT.
#
# Usage:
#   scripts/maix/mruby_build.bash [BUILD_DIR, default ./build-maix-mruby]
#
# Needs on PATH: ruby, rake, a native C/C++ compiler (the host half), bison
# and gperf (the pinned fork commit (mruby-defined-keyword, docs/patch-fork-tracking.md) touches mruby-compiler's
# keywords, forcing lex.def to regenerate -- same reason the `psp` CI job
# installs them), and either PlatformIO's Kendryte toolchain (present after
# any `pio run -e maix_amigo`, which build_config.rb prefers) or a
# hand-installed riscv64-unknown-elf-gcc. CI's `maix` job installs all of
# this; the Unicode tables below are copied from data/unicode-mappings/ the
# same way the `psp` job stages them (same pins, same hashes).
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
build_dir="${1:-$root/build-maix-mruby}"
# Maix uses nfcxx's mrbbc runtime (3rd/mruby has been removed).
exec "$root/scripts/maix/mrbbc_mruby.bash" "$build_dir"
