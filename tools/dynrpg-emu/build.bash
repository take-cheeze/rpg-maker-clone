#!/usr/bin/env bash
# Builds dynrpg-emu. Needs gcc, g++, ruby and 3rd/tiny386. Given plugin DLLs,
# their code is translated ahead of time and built in; this needs objdump.
# EMU_MAIN and EMU_NAME build another front end of the machine (tools/rgss-dll-host).
# Usage: tools/dynrpg-emu/build.bash <out-dir> [plugin.dll...]
set -euo pipefail

src=$(cd "$(dirname "$0")" && pwd)
core=$src/../../3rd/tiny386
out=$1
shift
mkdir -p "$out"

# Without ENABLE_FPU the core skips floating point without a word.
defines=(-DI386_ENABLE_FPU -DI386_ENABLE_MMX -DI386_ENABLE_SSE -DI386_ENABLE_SSE2)
"${CC:-gcc}" -O2 -w "${defines[@]}" -I"$core" -c -o "$out/fpu.o" "$src/x87.c"
"${CC:-gcc}" -O2 -w "${defines[@]}" -I"$core" -c -o "$out/core.o" "$src/core.c"

# The translated code goes into its own directory, so that no file of an earlier
# build is picked up.
cp "$src/aot_none.c" "$out/aot_none.c"
tables=("$out/aot_none.c")
if [ $# -gt 0 ]; then
  generated=$(mktemp -d "$out/aot.XXXXXX")
  ruby "$src/translate.rb" "$generated" "$@"
  tables=("$generated"/*.c)
fi
printf '%s\n' "${tables[@]}" |
  xargs -P "$(nproc)" -I{} sh -c '"${CC:-gcc}" -O2 -ffp-contract=off -I"$2" -c -o "${1%.c}.o" "$1"' sh {} "$src"
ruby "$src/../dynrpg-host/font.rb" "$out/font.hpp"

objects=()
for table in "${tables[@]}"; do objects+=("${table%.c}.o"); done

"${CXX:-g++}" -std=c++17 -O2 -Wall -Wextra -I"$core" -I"$out" -o "$out/${EMU_NAME:-dynrpg-emu}" \
  "${EMU_MAIN:-$src/host.cpp}" "$src/machine.cpp" "$src/runtime.cpp" "$src/runtime_more.cpp" "$src/runtime_win32.cpp" \
  "$out/core.o" "$out/fpu.o" "${objects[@]}" -lm
