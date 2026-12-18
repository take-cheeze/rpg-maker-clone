#!/usr/bin/env bash
# Builds the RPG2000/2003 app for a jailbroken iPod nano 7G (app/nano7/engine):
# the Wio Terminal's mrbbc engine library for Cortex-A8, uni-algo, then the app.
#
#   scripts/nano7/engine_build.bash NANOAPPS_DIR [BUILD_DIR]
#
# NANOAPPS_DIR is nano7-untethered's nanoapps directory. Needs arm-none-eabi-gcc,
# Python 3 with pyelftools and Ruby >= 3.4. Writes BUILD_DIR/app/rpg2k.hbapp.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
[ $# -ge 1 ] || { echo "usage: $0 NANOAPPS_DIR [BUILD_DIR]" >&2; exit 2; }
nanoapps="$(cd "$1" && pwd)"
build_dir="${2:-$root/build-nano7}"
mkdir -p "$build_dir/unialgo"
build_dir="$(cd "$build_dir" && pwd)"

arm-none-eabi-g++ -std=gnu++17 -O2 -c \
  -mcpu=cortex-a8 -mthumb -mfloat-abi=soft -mword-relocations -fno-pic \
  -ffunction-sections -fdata-sections -fno-exceptions -I "$root/3rd/uni-algo/include" \
  -DUNI_ALGO_DISABLE_CASE -DUNI_ALGO_DISABLE_PROP \
  -DUNI_ALGO_DISABLE_SCRIPT -DUNI_ALGO_DISABLE_SEGMENT_GRAPHEME \
  -DUNI_ALGO_DISABLE_SEGMENT_WORD -DUNI_ALGO_DISABLE_NFKC_NFKD \
  "$root/3rd/uni-algo/src/data.cpp" -o "$build_dir/unialgo/data.o"
rm -f "$build_dir/unialgo/libuni-algo.a"
arm-none-eabi-ar rcs "$build_dir/unialgo/libuni-algo.a" "$build_dir/unialgo/data.o"

# The Wio's passes without "debug": the app has a log file to keep error messages in.
export WIO_WORLD_STRIP="${WIO_WORLD_STRIP:-nofloat,inline,profiler}"

# SHINONOME_GOTHIC_SD_FILE unset in the generator keeps the kanji face in the image.
MRBBC_TARGET=nano7 \
  MRBBC_BOARD_DEFS="-DWIO_TERMINAL -DRGSS_WIO_EXTERNAL_HAL -DNANO7_BUILD" \
  "$root/scripts/wio/mrbbc_mruby.bash" "$build_dir"

make -C "$root/app/nano7/engine" -j"$(nproc)" NANOAPPS="$nanoapps" MRUBY_BUILD="$build_dir" \
  UNIALGO="$build_dir/unialgo" BUILD="$build_dir/app"
