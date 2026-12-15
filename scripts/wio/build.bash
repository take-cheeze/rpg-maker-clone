#!/usr/bin/env bash
# Builds the Wio game firmware (`pio run -e wio`) from a bare checkout: the wio-world static dispatch lists, the
# closed-world wio libmruby (WIO_MRUBY_BUILD_DIR), a standalone arm-none-eabi uni-algo (WIO_UNIALGO_LIB_DIR), then
# the firmware link. CI's `wio` job runs this.
#
# The link runs the cold code from the external QSPI flash (app/wio/qspi_xip.py), and fails if internal flash
# overflows or scripts/wio/qspi_xip_check.rb or scripts/wio/vector_table_check.rb does, or when too much of
# app/wio/qspi_xip_hot.txt names functions the firmware no longer has (scripts/wio/qspi_xip_hot.rb --check). WIO_QSPI_XIP=0 links all of
# it internally, which does not fit: that link runs with --noinhibit-exec, so the ELF and the size lines are the
# measurement, and only an undefined reference or a failed vector-table check fails the script.
#
# Usage:
#   scripts/wio/build.bash [BUILD_DIR, default ./build-wio]
#   WIO_ROM_GRAPH=GRAPH.c  link that ROM class graph (scripts/wio/rom_graph.bash)
#   WIO_ROM_GRAPH=probe    link the graph rom_graph.bash probe makes from this libmruby (BUILD_DIR/rom_graph.c)
# The link log is BUILD_DIR/pio-wio.log (scripts/wio/size_report.rb reads it); the ELF is .pio/build/wio/firmware.elf.
#
# Needs pio on PATH and what scripts/bc2cpp/static_dispatch_lists.bash needs (ruby with prism, rake, gcc, bison,
# gperf): the nix `bc2cpp` shell. MRBC, when set, is a host mrbc of this tree's mruby pin (else one is built).
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
build_dir="${1:-$root/build-wio}"
mkdir -p "$build_dir"
build_dir="$(cd "$build_dir" && pwd)"
cd "$root" || exit 1
# The nix shell's LD is the host linker, which the cross build would otherwise pick up.
unset LD

# The arm-none-eabi toolchain, the Arduino framework and the lib_deps whose headers the mruby-rgss HAL compiles
# against. A fresh machine has none of them until PlatformIO installs them.
pio pkg install -s -e wio
pio pkg install -s -e wio_sd_upload
pio_home="${PLATFORMIO_CORE_DIR:-$HOME/.platformio}"
toolchain="$pio_home/packages/toolchain-gccarmnoneeabi/bin"
export PATH="$toolchain:$PATH"
framework="$pio_home/packages/framework-arduino-samd-seeed"

if [ "${WIO_MRBBC:-0}" != 1 ]; then
  lists="$(BC2CPP_LISTS_WORLD=wio scripts/bc2cpp/static_dispatch_lists.bash "$build_dir")"
  export BC2CPP_STATIC_DISPATCH_LISTS="$lists"
fi

# uni-algo is header-only but for the tables in src/data.cpp, built with cmake/uni-algo-trim.cmake's defines (the
# PUBLIC list plus the data-TU-only NFKC/NFKD one) and the firmware's Cortex-M4F flags.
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

# The framework's own headers, so the HAL's wio.o has the ABI the PlatformIO objects have (build_config.rb,
# RGSS_WIO_ARDUINO_INCLUDES).
inc=""
for d in "$framework"/libraries/*/ "$framework"/libraries/*/src/; do inc="$inc${d%/}:"; done
inc="$inc$pio_home/packages/framework-cmsis-atmel/CMSIS/Device/ATMEL/samd51/include"
inc="$inc:$pio_home/packages/framework-cmsis/CMSIS/Core/Include:$framework/cores/arduino"
inc="$inc:$framework/variants/wio_terminal:$root/.pio/libdeps/wio_sd_upload/Seeed Arduino FS/src:$root/app/wio"

if [ "${WIO_MRBBC:-0}" = 1 ]; then
  "$root/scripts/wio/mrbbc_mruby.bash" "$build_dir" "$inc"
else
  # shellcheck source=scripts/mruby/standalone_prep.bash
  . "$root/scripts/mruby/standalone_prep.bash"
  (
    cd "$root/3rd/mruby" || exit 1
    RPGMAKER_BC2CPP=1 MRUBY_TARGET=wio MRUBY_BUILD_DIR="$build_dir" PROJECT_BUILD_DIR="$build_dir" \
      RGSS_WIO_ARDUINO_INCLUDES="$inc" MRUBY_CONFIG="$root/build_config.rb" rake -m -j"$(nproc)"
  )

  # Without mruby-bigint (build_config.rb) no Integer pool literal may reach the wio world's bytecode.
  if [ "${WIO_BIGINT:-0}" != 1 ]; then
    # nfcxx's mrbc_rb (no C mrbc is built): its --disasm listing has the -v instruction lines the check reads.
    mrbc_disasm="$build_dir/mrbc_disasm"
    printf '#!/bin/bash\nargs=(); for a in "$@"; do [ "$a" = -v ] && continue; args+=("$a"); done\nexec "%s" --disasm "${args[@]}"\n' "$root/3rd/nfcxx/bc2cpp/tools/mrbc_rb/bin/mrbc_rb" > "$mrbc_disasm"
    chmod +x "$mrbc_disasm"
    ruby "$root/scripts/wio/bignum_literal_check.rb" "$mrbc_disasm" --self-test
    ruby "$root/scripts/wio/bignum_literal_check.rb" "$mrbc_disasm" "$build_dir"
  fi

  # ROM_GRAPH: WIO_ROM_GRAPH=GRAPH.c (scripts/wio/rom_graph.bash) puts the boot's classes in flash; without it the
  # firmware links an empty graph and every class is on the heap.
  if [ "${WIO_ROM_GRAPH:-}" = probe ]; then
    "$root/scripts/wio/rom_graph.bash" probe "$build_dir" "$build_dir/rom_graph.c"
  else
    "$root/scripts/wio/rom_graph.bash" lib "$build_dir" "${WIO_ROM_GRAPH:-}"
  fi
fi

log="$build_dir/pio-wio.log"
# WIO_BUILD_FLAGS: extra firmware flags, e.g. -DWIO_SERIAL_WAIT_MS=5000 (wio_game_main.cxx).
flags="-Wl,--print-memory-usage ${WIO_BUILD_FLAGS:-}"
[ "${WIO_QSPI_XIP:-1}" = 0 ] && flags="-Wl,--noinhibit-exec $flags"
# The mrbbc world keeps Floats (mruby_compat has no MRB_NO_FLOAT), and its natives format them with printf.
# STACK_RESERVE (app/wio/src/wio_sbrk.cxx): its own reserve.
[ "${WIO_MRBBC:-0}" = 1 ] && flags="-Wl,-u,_printf_float -DWIO_MRBBC_STACK_RESERVE=4096 $flags"
rc=0
WIO_MRUBY_BUILD_DIR="$build_dir/wio" WIO_UNIALGO_LIB_DIR="$unialgo" PLATFORMIO_BUILD_FLAGS="$flags" \
  pio run -e wio >"$log" 2>&1 || rc=$?
cat "$log"
elf="$root/.pio/build/wio/firmware.elf"
undefined="$(grep -c 'undefined reference' "$log" || true)"
echo "undefined refs: $undefined"
grep -E "region \`[A-Z]+' overflowed by [0-9]+ bytes" "$log" || true
[ "$undefined" = 0 ] || exit 1
# With --noinhibit-exec pio still exits non-zero on the overflow; the ELF must exist all the same.
[ -s "$elf" ] || { echo "error: pio run -e wio (exit $rc) wrote no $elf" >&2; exit 1; }
ruby "$root/scripts/wio/vector_table_check.rb" "$elf"
ruby "$root/scripts/wio/float_printf_check.rb" "$elf"
if [ "${WIO_QSPI_XIP:-1}" != 0 ]; then
  [ "$rc" = 0 ] || { echo "error: pio run -e wio failed (exit $rc)" >&2; exit 1; }
  ruby "$root/scripts/wio/qspi_xip_check.rb" "$elf" "$toolchain/arm-none-eabi-"
  if [ "${WIO_MRBBC:-0}" != 1 ]; then
    NM="$toolchain/arm-none-eabi-nm" ruby "$root/scripts/wio/qspi_xip_hot.rb" --check "$elf"
  fi
fi
