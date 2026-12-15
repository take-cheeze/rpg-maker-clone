#!/usr/bin/env bash
# Builds the SL6806 (Jointbees/YP3 MP3 player) firmware: the Wio Terminal's closed-world engine library
# (MRUBY_TARGET=wio, with app/sl6806 supplying the display/input HAL: RGSS_WIO_EXTERNAL_HAL), a standalone uni-algo,
# the game image, then app/sl6806's link. See app/sl6806/README.md.
#
# Usage: scripts/sl6806/build.bash [BUILD_DIR, default ./build-sl6806] [GAME_DIR]
#   SL6806_STEPS="lib app"  which halves to run (default both)
#   SL6806_DEV=1            the poll-mode firmware (app/sl6806/README.md), into BUILD_DIR/app-dev
#   SL6806_MRBBC=1          the engine library from nfcxx's mrbbc (scripts/wio/mrbbc_mruby.bash): no mruby VM
# Needs what scripts/wio/build.bash needs (the nix `bc2cpp` shell) and the PlatformIO arm-none-eabi toolchain.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
build_dir="${1:-$root/build-sl6806}"
mkdir -p "$build_dir"
build_dir="$(cd "$build_dir" && pwd)"
game_dir="${2:-}"
steps="${SL6806_STEPS:-lib app}"
cd "$root" || exit 1
unset LD

pio_home="${PLATFORMIO_CORE_DIR:-$HOME/.platformio}"
toolchain="$pio_home/packages/toolchain-gccarmnoneeabi/bin"
[ -x "$toolchain/arm-none-eabi-gcc" ] || pio pkg install -s -e wio
sl6806="$root/3rd/sl6806"
[ -f "$sl6806/cores/sl6806/Arduino.h" ] || git submodule update --init 3rd/sl6806

mrbbc="${SL6806_MRBBC:-0}"

if [[ " $steps " == *" lib "* ]]; then
  unialgo="$build_dir/unialgo"
  if [ ! -s "$unialgo/libuni-algo.a" ]; then
    mkdir -p "$unialgo"
    "$toolchain/arm-none-eabi-g++" -std=gnu++17 -Os -c \
      -mcpu=cortex-m4 -mthumb -mfloat-abi=hard -mfpu=fpv4-sp-d16 \
      -I "$root/3rd/uni-algo/include" \
      -DUNI_ALGO_DISABLE_CASE -DUNI_ALGO_DISABLE_PROP \
      -DUNI_ALGO_DISABLE_SCRIPT -DUNI_ALGO_DISABLE_SEGMENT_GRAPHEME \
      -DUNI_ALGO_DISABLE_SEGMENT_WORD -DUNI_ALGO_DISABLE_NFKC_NFKD \
      "$root/3rd/uni-algo/src/data.cpp" -o "$unialgo/data.o"
    "$toolchain/arm-none-eabi-ar" rcs "$unialgo/libuni-algo.a" "$unialgo/data.o"
  fi
fi

if [[ " $steps " == *" lib "* ]] && [ "$mrbbc" = 1 ]; then
  # The Wio's mrbbc world, with this board's defines and Arduino core.
  PATH="$toolchain:$PATH" \
    MRBBC_BOARD_DEFS="-DWIO_TERMINAL -DRGSS_WIO_EXTERNAL_HAL -DSL6806=1 -DF_CPU=64000000UL" \
    "$root/scripts/wio/mrbbc_mruby.bash" "$build_dir" "$sl6806/cores/sl6806:$sl6806/variants/p20_player"
elif [[ " $steps " == *" lib "* ]]; then
  lists="$(BC2CPP_LISTS_WORLD=wio scripts/bc2cpp/static_dispatch_lists.bash "$build_dir")"
  export BC2CPP_STATIC_DISPATCH_LISTS="$lists"

  echo "error: SL6806 build is not yet migrated to mrbbc (3rd/nfcxx); 3rd/mruby has been removed." >&2
  exit 1
fi

if [[ " $steps " == *" app "* ]]; then
  app_dir="$build_dir/app"
  [ "${SL6806_DEV:-0}" = 1 ] && app_dir="$build_dir/app-dev"
  args=(BUILD_DIR="$app_dir" DEV="${SL6806_DEV:-0}" MRUBY_BUILD_DIR="$build_dir/wio" UNIALGO_DIR="$build_dir/unialgo"
        SL6806_DIR="$sl6806" PREFIX="$toolchain/arm-none-eabi-" MRBBC="$mrbbc")
  [ -n "$game_dir" ] && args+=(GAME_DIR="$game_dir")
  make -C "$root/app/sl6806" "${args[@]}" -j"$(nproc)"
fi
