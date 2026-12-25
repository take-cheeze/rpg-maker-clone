#!/usr/bin/env bash
# Builds dynrpg-emu and runs it against dynrpg-host's test plugin. Needs gcc,
# g++, the 3rd/tiny386 submodule and the i686 MinGW compiler for the plugin.
# Usage: tools/dynrpg-emu/test.bash [build-dir]
set -euo pipefail

src=$(cd "$(dirname "$0")" && pwd)
out=${1:-$(mktemp -d)}
mkdir -p "$out"
out=$(cd "$out" && pwd)

"$src/build.bash" "$out"
"${MINGW_CXX:-i686-w64-mingw32-g++}" -std=c++17 -O1 -Wall -shared -static -s \
  -o "$out/fixture.dll" "$src/../dynrpg-host/fixture.cpp"

"${MINGW_CC:-i686-w64-mingw32-gcc}" -std=gnu99 -O1 -fno-builtin -Wall -shared -static-libgcc -s \
  -o "$out/runtime_fixture.dll" "$src/runtime_fixture.c"

# The same plugins, translated ahead of time.
"$src/build.bash" "$out/translated" "$out/fixture.dll" "$out/runtime_fixture.dll"

# test.bmp: 2x2, red and colour 0 above green and blue; colour 0 is see-through.
image() {
  printf 'BM\x4e\0\0\0\0\0\0\0\x46\0\0\0\x28\0\0\0\2\0\0\0\2\0\0\0\1\0\x8\0\0\0\0\0\x8\0\0\0\0\0\0\0\0\0\0\0\4\0\0\0\0\0\0\0'
  printf '\xff\xff\xff\0\0\0\xff\0\0\xff\0\0\xff\0\0\0\2\3\0\0\1\0\0\0'
}
image >"$out/test.bmp"
white=$(printf 'ffff%.0s' $(seq 76800))
black=$(printf '0000%.0s' $(seq 320))

# The requests dynrpg-host's test sends, plus the fixture's commands that play
# sounds and read the database.
requests=$(printf '%s\n' R 'D 1 Alex' 'D 2 Brian' 'A 2 Zed' 'K 2 3 6' 'P 2' 'C 0 @len 5, n1' 'C 0 @len 6, n2' \
  'C 0 @lines two%0Athree%0Afour' 'C 0 @hero 2' 'C 0 @root 2' . N . \
  'L 2 4 90 70 8 20 0 3 0 0 0 1 2 0 0 0 0 0 0 0 100 9 23 11 12 13' 'V 1 9' 'C 0 @stats 2' . \
  'T 1' . "I $white" 'T 1' . "U 2 $black" 'T 1' . 'T 0' 'T 0' . 'T 6' . 'T 0' . 'W 3' . 'O 3' . 'O 4' .)
log=$(cd "$out" && ./dynrpg-emu --serve fixture.dll <<<"$requests")
printf '%s\n' "$log"

expect() {
  grep -qF -- "$1" <<<"$log" || { echo "FAIL: missing: $1" >&2; exit 1; }
}
line() {
  grep -qxF -- "$1" <<<"$log" || { echo "FAIL: missing line: $1" >&2; exit 1; }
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
# Drawn on white: half visible, then opaque and stretched, then by hand.
expect 'fixture: image 2x2'
line $'\x01G'
line $'\x01I 1 2 fbef'
line $'\x01I 2 2 7fef7bff'
line $'\x01I 3 10 f800f800'
line $'\x01I 4 10 07e007e0001f001f'
line $'\x01I 239 5 1234'
# The next frame, whose third row came black by itself.
line $'\x01I 2 2 03e0000f'
[ "$(grep -c $'^\x01I ' <<<"$log")" = 10 ] || { echo 'FAIL: other pixels changed' >&2; exit 1; }
expect 'fixture: stats Zed level 4 hp 70/100 shield 2'
expect 'fixture: attack 30'
line $'\x01L 2 2 60'
line $'\x01L 2 6 10'
line $'\x01L 2 11 0'
line $'\x01K 2 3 5 6'
line $'\x01V 1 5'
# Once: a plugin whose onFrame faulted gets no more frames.
[ "$(grep -cxF 'abandoned: onFrame' <<<"$log")" = 1 ] || { echo 'FAIL: onFrame ran on' >&2; exit 1; }
! grep -qxF $'\x01V 1 7' <<<"$log" || { echo 'FAIL: a frame after the fault' >&2; exit 1; }
line $'\x01F'
expect "fixture: load 3 'kept'"
expect "fixture: load 4 ''"
# Translated code must answer the same, and in check mode agree with the
# interpreter after every block.
rm -f "$out"/Save??.dyn
translated=$(cd "$out" && DYNRPG_AOT_CHECK=1 translated/dynrpg-emu --serve fixture.dll <<<"$requests")
[ "$translated" = "$log" ] || { echo 'FAIL: translated code answers differently' >&2; exit 1; }

source "$src/../dynrpg-host/hooks_test.bash"
check_hooks "$out" ./dynrpg-emu --serve fixture.dll
check_hooks "$out" env DYNRPG_AOT_CHECK=1 translated/dynrpg-emu --serve fixture.dll

# The runtime's functions must answer what Wine's do (tools/dynrpg-host/test.bash).
for emu in ./dynrpg-emu translated/dynrpg-emu; do
  rm -f "$out"/runtime.{txt,ini}
  [ ! -d "$out/runtime.dir" ] || rmdir "$out/runtime.dir"
  (cd "$out" && DYNRPG_AOT_CHECK=1 "$emu" --serve runtime_fixture.dll </dev/null) |
    diff "$src/runtime_fixture.txt" - || { echo "FAIL: $emu answers differently" >&2; exit 1; }
done
echo 'dynrpg-emu test: PASS'
