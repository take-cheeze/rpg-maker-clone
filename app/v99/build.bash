#!/usr/bin/env bash
# Builds the V99 board tests: app/v99/build.bash [BUILD_DIR]. Needs a csky-elf toolchain (CSKY_PREFIX).
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
out="${1:-$root/build-v99}"
tool="${CSKY_PREFIX:-csky-elf-}"
mkdir -p "$out"
src="$root/app/v99/src"
for test in hal files; do
  extra=()
  [ "$test" = files ] && extra=("$src/v99_files.cxx")
  "${tool}g++" -mcpu=ck803 -Os -Wall -Wextra -Werror -fno-exceptions -fno-rtti -fno-threadsafe-statics \
    -ffunction-sections -fdata-sections -nostartfiles -I"$root/include" -I"$src" \
    -T "$root/app/v99/v99.ld" -Wl,--gc-sections \
    "$src/v99_start.S" "$src/v99_lcd.cxx" "${extra[@]}" "$src/v99_${test}_test.cxx" -lc -lnosys -o "$out/v99_${test}_test.elf"
  "${tool}objcopy" -O binary "$out/v99_${test}_test.elf" "$out/v99_${test}_test.bin"
done
echo "built $out/v99_{hal,files}_test.bin; pack one with app/v99/pack.py"
