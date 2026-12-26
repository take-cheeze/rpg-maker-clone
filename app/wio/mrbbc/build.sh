#!/usr/bin/env bash
# A Ruby program for the Seeed Wio Terminal (ATSAMD51P19: Cortex-M4F, Thumb-2, 512 KiB flash, 192 KiB SRAM, newlib):
# mrbc_rb compiles it to RITE bytecode, mrbbc_lower --pointer=4 lowers it for ILP32, scripts/pathb-c-emit.rb writes it as
# C, and arm-none-eabi-gcc builds that, the runtime (tests/mrbbc/runtime/mrbrt.c) and Naraku (the Regexp, cross-built
# once for the Cortex-M4F) for -mcpu=cortex-m4 -mthumb -mfloat-abi=hard -mfpu=fpv4-sp-d16 (3rd/nfcxx/docs/notes/
# mrbbc-pathb.md, "The Wio Terminal"). The lowering, the C emitter and the runtime are nfcxx's (NFCXX_DIR, default
# 3rd/nfcxx; the paths above are inside it).
#
#   app/wio/mrbbc/build.sh [--arduino] [--elf] PROGRAM.rb OUTDIR
#
# OUTDIR gets NAME.c (the program as C), NAME.o (its object: the entry is `void mrb_irep_0(MV *ret)`, run by mrbbc_run),
# mrbrt.o (the runtime, trimmed to the builtins this program reaches) and libnaraku.a (empty unless the program names Regexp, URI or grapheme_clusters): the files an Arduino sketch or a PlatformIO project links (with -lm). With --elf
# it also links NAME.elf, a test image for qemu-system-arm -M mps2-an386 with semihosting (startup.c and wio.ld hold it
# to the Wio's flash and SRAM; app/wio/mrbbc/qemu.sh runs it), and prints its size.
# --arduino gives the program the Arduino API (mrbbc_arduino.c: pinMode, digitalWrite, ..., HIGH, LED_BUILTIN, Serial):
# the lowering takes its eight functions and Serial's seven methods as native methods, and OUTDIR also gets
# mrbbc_arduino.o, which calls the Arduino core's functions and the sketch's serial shims (the sketch runs
# mrbbc_arduino_init before mrb_irep_0). With --elf the image's core and sketch are
# arduino_stubs.c (stubs that print each call, and a setup()/loop() main) instead of the runtime's driver.c.
# MRBBC_VALUE is the value layout (4, the default here: a 32-bit word; or 8 or 16); WIO_CFLAGS adds compile flags (the
# default optimization is -Os); MRBC names the Ruby compiler (tools/mrbc_rb/bin/mrbc_rb, which needs bundle exec's Prism).
# The lowering and Naraku are built once under build/wio-mrbbc (WIO_MRBBC_WORK).
set -eu
root=$(cd "$(dirname "$0")/../../.." && pwd)
here=$root/app/wio/mrbbc
nfcxx=${NFCXX_DIR:-$root/3rd/nfcxx}
rt=$nfcxx/tests/mrbbc/runtime
work=${WIO_MRBBC_WORK:-$root/build/wio-mrbbc}
elf=0
arduino=0
while [ $# -gt 0 ]; do
  case $1 in
    --elf) elf=1 ;;
    --arduino) arduino=1 ;;
    *) break ;;
  esac
  shift
done
if [ $# -ne 2 ]; then
  echo "usage: $0 [--arduino] [--elf] PROGRAM.rb OUTDIR" >&2
  exit 2
fi
rb=$1
out=$2
name=$(basename "$rb" .rb)
VALUE=${MRBBC_VALUE:-4}
MRBC=${MRBC:-$nfcxx/bc2cpp/tools/mrbc_rb/bin/mrbc_rb}
export MRBC_FALLBACK=${MRBC_FALLBACK:-/nonexistent}
CC=arm-none-eabi-gcc
CPU="-mcpu=cortex-m4 -mthumb -mfloat-abi=hard -mfpu=fpv4-sp-d16"
CFLAGS="$CPU -std=c99 -Os -ffunction-sections -fdata-sections -Wall -Wextra -Werror ${WIO_CFLAGS:-}"
command -v "$CC" > /dev/null || { echo "wio: needs $CC (Debian/Ubuntu: gcc-arm-none-eabi libnewlib-arm-none-eabi)" >&2; exit 77; }
mkdir -p "$out"

# the lowering, built once (rebuilt when a source is newer)
lower=$work/mrbbc_lower
src=$nfcxx/tools/mrbbc
if [ ! -x "$lower" ] || [ -n "$(find "$src" -newer "$lower" -name '*.[ch]pp' | head -n 1)" ]; then
  mkdir -p "$(dirname "$lower")"
  c++ -std=c++17 -O2 -Wall -Wextra -Werror -I"$src" -o "$lower" "$src/mrb_rite.cpp" "$src/mrb_lower.cpp" \
    "$src/mrbbc_lower_main.cpp"
fi
"$MRBC" -o "$out/$name.rite" "$rb" > /dev/null
native=
if [ "$arduino" -eq 1 ]; then
  for m in pinMode digitalWrite digitalRead analogRead analogWrite delay millis micros \
    begin print println write available read flush; do
    native="$native --native-method=$m"
  done
fi
# shellcheck disable=SC2086
"$lower" --value="$VALUE" --pointer=4 --sym-names $native "$out/$name.rite" > "$out/$name.ir"
ruby "$nfcxx/scripts/pathb-c-emit.rb" "$out/$name.ir" > "$out/$name.c"
# shellcheck disable=SC2086
$CC $CFLAGS -DMRBBC_VALUE="$VALUE" -I"$rt" -c -o "$out/$name.o" "$out/$name.c"
# Naraku for the Cortex-M4F, only for a program that names what needs it: it is large for a 512 KiB flash.
# -fno-pic: its Makefile asks for -fPIC, which a static image has no use for.
rm -f "$out/libnaraku.a"
if grep -qE '\(string "(Regexp|URI|grapheme_clusters)\\000"\)' "$out/$name.ir"; then
  rx_out=$(CC="$CC" AR=arm-none-eabi-ar CFLAGS="-Os $CPU -ffunction-sections -fdata-sections -fno-pic" \
    "$rt/naraku.sh" "$work/naraku-m4f")
  rx_flags="-I$(printf '%s\n' "$rx_out" | sed -n 1p)"
  cp "$(printf '%s\n' "$rx_out" | sed -n 2p)" "$out/libnaraku.a"
else
  rx_flags=-DMRBBC_NO_REGEXP=1
  arm-none-eabi-ar rcs "$out/libnaraku.a"
fi
# The firmware's size-only runtime defines (scripts/wio/mrbbc_mruby.bash): newlib's libm, and no per-site caches. Without
# them the full runtime this build links is past the 512 KiB flash.
RT_FLAGS="-DMRBBC_CRMATH=0 -DMRBBC_LOOKUP_CACHE=8 -DMRBBC_NO_SYM_CACHE=1 -DMRBBC_NO_GVAR_CACHE=1 -DMRBBC_NO_IVAR_CACHE=1"
# The runtime is trimmed to the builtin codes this program reaches (nfcxx's scripts/mrbbc-used-builtins.rb, as its own
# Cortex-M4 tests link it): the whole of it no longer fits the flash with 8-byte values. The files of OUTDIR are this
# program's, so its mrbrt.o is too.
ruby "$nfcxx/scripts/mrbbc-used-builtins.rb" "$out/$name.ir" "$rt" > "$out/$name.used.h"
# shellcheck disable=SC2086
$CC $CFLAGS $RT_FLAGS -DMRBBC_VALUE="$VALUE" -I"$rt" $rx_flags -include "$out/$name.used.h" -c -o "$out/mrbrt.o" "$rt/mrbrt.c"
objs=
if [ "$arduino" -eq 1 ]; then
  # shellcheck disable=SC2086
  $CC $CFLAGS -DMRBBC_VALUE="$VALUE" -I"$rt" -c -o "$out/mrbbc_arduino.o" "$here/mrbbc_arduino.c"
  objs=$out/mrbbc_arduino.o
fi
[ "$elf" -eq 1 ] || exit 0

if [ "$arduino" -eq 1 ]; then
  # shellcheck disable=SC2086
  $CC $CFLAGS -DMRBBC_VALUE="$VALUE" -I"$rt" -c -o "$out/driver.o" "$here/arduino_stubs.c"
else
  # shellcheck disable=SC2086
  $CC $CFLAGS -DMRBBC_VALUE="$VALUE" -I"$rt" -c -o "$out/driver.o" "$rt/driver.c"
fi
# shellcheck disable=SC2086
$CC $CFLAGS -c -o "$out/startup.o" "$here/startup.c"
# shellcheck disable=SC2086
$CC $CPU --specs=rdimon.specs -nostartfiles -Wl,--wrap=_sbrk -T "$here/wio.ld" -Wl,--gc-sections -o "$out/$name.elf" "$out/startup.o" \
  "$out/driver.o" "$out/$name.o" $objs "$out/mrbrt.o" "$out/libnaraku.a" -lm
arm-none-eabi-size "$out/$name.elf"
