#!/usr/bin/env bash
# Builds the V99 board test: app/v99/build.bash [BUILD_DIR]. Needs a csky-elf toolchain (CSKY_PREFIX).
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
out="${1:-$root/build-v99}"
tool="${CSKY_PREFIX:-csky-elf-}"
mkdir -p "$out"
src="$root/app/v99/src"
"${tool}g++" -mcpu=ck803 -Os -Wall -Wextra -Werror -fno-exceptions -fno-rtti -fno-threadsafe-statics \
  -ffunction-sections -fdata-sections -nostartfiles -I"$root/include" -I"$src" \
  -T "$root/app/v99/v99.ld" -Wl,--gc-sections \
  "$src/v99_start.S" "$src/v99_lcd.cxx" "$src/v99_hal_test.cxx" -o "$out/v99_hal_test.elf"
"${tool}objcopy" -O binary "$out/v99_hal_test.elf" "$out/v99_hal_test.bin"
echo "built $out/v99_hal_test.bin; pack it with app/v99/pack.py"
