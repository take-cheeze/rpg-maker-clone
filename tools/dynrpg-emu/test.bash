#!/usr/bin/env bash
# Builds dynrpg-emu and runs it against dynrpg-host's test plugin. Needs gcc,
# g++, the 3rd/tiny386 submodule and the i686 MinGW compiler for the plugin.
# Usage: tools/dynrpg-emu/test.bash [build-dir]
set -euo pipefail

src=$(cd "$(dirname "$0")" && pwd)
out=${1:-$(mktemp -d)}
mkdir -p "$out"

core=$src/../../3rd/tiny386
# Without ENABLE_FPU the core skips floating point without a word.
defines=(-DI386_ENABLE_FPU -DI386_ENABLE_MMX -DI386_ENABLE_SSE -DI386_ENABLE_SSE2)
for c in i386 fpu; do
  "${CC:-gcc}" -O2 -w "${defines[@]}" -c -o "$out/$c.o" "$core/$c.c"
done
"${CXX:-g++}" -std=c++17 -O2 -Wall -Wextra -I"$core" -o "$out/dynrpg-emu" \
  "$src/host.cpp" "$src/machine.cpp" "$src/runtime.cpp" "$out/i386.o" "$out/fpu.o" -lm
"${MINGW_CXX:-i686-w64-mingw32-g++}" -std=c++17 -O1 -Wall -shared -static -s \
  -o "$out/fixture.dll" "$src/../dynrpg-host/fixture.cpp"

# The requests dynrpg-host's test sends, plus the fixture's commands that play
# sounds and read the database.
log=$(cd "$out" && printf '%s\n' R 'D 1 Alex' 'D 2 Brian' 'A 2 Zed' 'K 2 3' 'P 2' 'C 0 @len 5, n1' 'C 0 @len 6, n2' \
  'C 0 @lines two%0Athree%0Afour' 'C 0 @hero 2' 'C 0 @root 2' . N . 'W 3' . 'O 3' . 'O 4' . | ./dynrpg-emu --serve fixture.dll)
printf '%s\n' "$log"

expect() {
  grep -qF -- "$1" <<<"$log" || { echo "FAIL: missing: $1" >&2; exit 1; }
}
expect 'fixture: onStartup fixture system=1 testPlay=0'
expect 'fixture: stack balanced=1 result=0'
expect 'MessageBox: [fixture] hello'
expect 'abandoned: onInitFinished'
expect $'\x01V 5 4'
expect $'\x01V 6 3'
expect 'fixture: 2 CR LF'
expect 'fixture: hero Brian party 2'
expect 'fixture: root 1414'
expect 'sound: play cursor volume 100 speed 100 pan 50'
expect "fixture: load 3 'kept'"
expect "fixture: load 4 ''"
echo 'dynrpg-emu test: PASS'
