#!/usr/bin/env bash
# Builds the Cardputer (ESP32-S3) firmware: the Wio engine library on nfcxx's mrbbc for Xtensa
# (scripts/wio/mrbbc_mruby.bash with MRBBC_TARGET=xtensa), a standalone uni-algo, then app/cardputer's PlatformIO link.
# XTENSA_CHIP=esp32c5 is the ESP32-C5 (RISC-V; MRBBC_TARGET=riscv), as scripts/c5/build.bash sets it.
# See app/cardputer/README.md.
#
# Usage: scripts/cardputer/build.bash [BUILD_DIR, default ./build-cardputer]
#   CARDPUTER_STEPS="lib app"  which halves to run (default both)
#   CARDPUTER_ENV=cardputer_term512  the TERM512 case's screen instead of the built-in one
#   XTENSA_CHIP=esp32  CARDPUTER_APP=m5core  another board's project (scripts/m5core/build.bash)
#   CARDPUTER_APP=c5 XTENSA_CHIP=esp32c5 CARDPUTER_ENV=c5 CARDPUTER_BOARD_DEF=-DC5_TOUCH_LCD28=1 (scripts/c5/build.bash)
# Needs pio on PATH (it installs the Xtensa toolchain and ESP-IDF) and the nix `mrbbc` shell's Ruby and host compilers.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
build_dir="${1:-$root/build-cardputer}"
mkdir -p "$build_dir"
build_dir="$(cd "$build_dir" && pwd)"
steps="${CARDPUTER_STEPS:-lib app}"
cd "$root" || exit 1
unset LD

chip="${XTENSA_CHIP:-esp32s3}"
app="$root/app/${CARDPUTER_APP:-cardputer}"
pio_env="${CARDPUTER_ENV:-cardputer}"
cd "$app"
pio pkg install -s -e "$pio_env"
cd "$root"
pio_home="${PLATFORMIO_CORE_DIR:-$HOME/.platformio}"
# The chip picks the target: the ESP32-C5 is RISC-V (ESP-IDF's riscv32 gcc), the others Xtensa.
case "$chip" in
  esp32c5)
    target=riscv
    toolchain="$pio_home/packages/toolchain-riscv32-esp/bin"
    cc="$toolchain/riscv32-esp-elf-"
    arch="-march=rv32imac_zicsr_zifencei -mabi=ilp32 -specs=picolibc.specs"
    ;;
  *)
    target=xtensa
    toolchain="$pio_home/packages/toolchain-xtensa-esp-elf/bin"
    cc="$toolchain/xtensa-$chip-elf-"
    arch="-mlongcalls"
    ;;
esac
export PATH="$toolchain:$PATH"

if [[ " $steps " == *" lib "* ]]; then
  unialgo="$build_dir/unialgo"
  if [ ! -s "$unialgo/libuni-algo.a" ]; then
    mkdir -p "$unialgo"
    "${cc}g++" -std=gnu++17 -Os $arch ${MRBBC_EXTRA_FLAGS:-} -c \
      -I "$root/3rd/uni-algo/include" \
      -DUNI_ALGO_DISABLE_CASE -DUNI_ALGO_DISABLE_PROP \
      -DUNI_ALGO_DISABLE_SCRIPT -DUNI_ALGO_DISABLE_SEGMENT_GRAPHEME \
      -DUNI_ALGO_DISABLE_SEGMENT_WORD -DUNI_ALGO_DISABLE_NFKC_NFKD \
      "$root/3rd/uni-algo/src/data.cpp" -o "$unialgo/data.o"
    "${cc}ar" rcs "$unialgo/libuni-algo.a" "$unialgo/data.o"
  fi
  # The kanji face is read from the card's game folder, which the engine sees as /rom.
  RGSS_SHINONOME_GOTHIC_SD_PATH=/rom/gothic.bin \
  MRBBC_TARGET="$target" XTENSA_CHIP="$chip" \
    MRBBC_BOARD_DEFS="-DWIO_TERMINAL -DRGSS_WIO_EXTERNAL_HAL ${CARDPUTER_BOARD_DEF:--DCARDPUTER=1} -DF_CPU=240000000UL" \
    "$root/scripts/wio/mrbbc_mruby.bash" "$build_dir" "$root/app/cardputer/include"
fi

if [[ " $steps " == *" app "* ]]; then
  cd "$app"
  CARDPUTER_MRUBY_BUILD_DIR="$build_dir/wio" CARDPUTER_UNIALGO_LIB_DIR="$build_dir/unialgo" \
    PLATFORMIO_BUILD_DIR="$build_dir/pio" pio run -e "$pio_env"
fi
