#!/usr/bin/env bash
# Builds the Cardputer (ESP32-S3) firmware: the Wio engine library on nfcxx's mrbbc for Xtensa
# (scripts/wio/mrbbc_mruby.bash with MRBBC_TARGET=xtensa), a standalone uni-algo, then app/cardputer's PlatformIO link.
# See app/cardputer/README.md.
#
# Usage: scripts/cardputer/build.bash [BUILD_DIR, default ./build-cardputer]
#   CARDPUTER_STEPS="lib app"  which halves to run (default both)
#   CARDPUTER_ENV=cardputer_term512  the TERM512 case's screen instead of the built-in one
# Needs pio on PATH (it installs the Xtensa toolchain and ESP-IDF) and the nix `mrbbc` shell's Ruby and host compilers.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
build_dir="${1:-$root/build-cardputer}"
mkdir -p "$build_dir"
build_dir="$(cd "$build_dir" && pwd)"
steps="${CARDPUTER_STEPS:-lib app}"
cd "$root" || exit 1
unset LD

cd "$root/app/cardputer"
pio pkg install -s -e cardputer
cd "$root"
pio_home="${PLATFORMIO_CORE_DIR:-$HOME/.platformio}"
toolchain="$pio_home/packages/toolchain-xtensa-esp-elf/bin"
export PATH="$toolchain:$PATH"
cc="$toolchain/xtensa-esp32s3-elf-"

if [[ " $steps " == *" lib "* ]]; then
  unialgo="$build_dir/unialgo"
  if [ ! -s "$unialgo/libuni-algo.a" ]; then
    mkdir -p "$unialgo"
    "${cc}g++" -std=gnu++17 -Os -mlongcalls -c \
      -I "$root/3rd/uni-algo/include" \
      -DUNI_ALGO_DISABLE_CASE -DUNI_ALGO_DISABLE_PROP \
      -DUNI_ALGO_DISABLE_SCRIPT -DUNI_ALGO_DISABLE_SEGMENT_GRAPHEME \
      -DUNI_ALGO_DISABLE_SEGMENT_WORD -DUNI_ALGO_DISABLE_NFKC_NFKD \
      "$root/3rd/uni-algo/src/data.cpp" -o "$unialgo/data.o"
    "${cc}ar" rcs "$unialgo/libuni-algo.a" "$unialgo/data.o"
  fi
  MRBBC_TARGET=xtensa \
    MRBBC_BOARD_DEFS="-DWIO_TERMINAL -DRGSS_WIO_EXTERNAL_HAL -DCARDPUTER=1 -DF_CPU=240000000UL" \
    "$root/scripts/wio/mrbbc_mruby.bash" "$build_dir" "$root/app/cardputer/include"
fi

if [[ " $steps " == *" app "* ]]; then
  cd "$root/app/cardputer"
  CARDPUTER_MRUBY_BUILD_DIR="$build_dir/wio" CARDPUTER_UNIALGO_LIB_DIR="$build_dir/unialgo" \
    PLATFORMIO_BUILD_DIR="$build_dir/pio" pio run -e "${CARDPUTER_ENV:-cardputer}"
fi
