#!/usr/bin/env bash
# Builds the V99 boot loader and board tests: app/v99/build.bash [BUILD_DIR]. Needs a csky-elf toolchain (CSKY_PREFIX).
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
out="${1:-$root/build-v99}"
tool="${CSKY_PREFIX:-csky-elf-}"
mkdir -p "$out"
src="$root/app/v99/src"
# build NAME LINKER_SCRIPT SOURCE...
build() {
  local name=$1 script=$2
  shift 2
  "${tool}g++" -mcpu=ck803 -Os -Wall -Wextra -Werror -fno-exceptions -fno-rtti -fno-threadsafe-statics \
    -ffunction-sections -fdata-sections -nostartfiles -I"$root/include" -I"$src" \
    -T "$root/app/v99/$script" -Wl,--gc-sections \
    "$src/v99_start.S" "$src/v99_lcd.cxx" "$@" -lc -lnosys -o "$out/$name.elf"
  "${tool}objcopy" -O binary "$out/$name.elf" "$out/$name.bin"
}
build v99_hal_test v99.ld "$src/v99_hal_test.cxx"
build v99_files_test v99.ld "$src/v99_files.cxx" "$src/v99_files_test.cxx"
build v99_boot v99.ld "$src/v99_files.cxx" "$src/v99_boot.cxx"
build v99_app_test v99_app.ld "$src/v99_app_test.cxx"
build v99_audio_test v99_app.ld "$src/v99_audio.cxx" "$src/v99_audio_test.cxx"
echo "built $out/v99_*.bin; see app/v99/README.md"
