#!/usr/bin/env bash
# Builds the host and the fixture plugin, runs one against the other and checks the report.
# Needs g++-mingw-w64-i686, ruby and, off Windows, wine with 32-bit support.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$(mktemp -d)}
mkdir -p "$out"
cxx=${CXX_I686:-i686-w64-mingw32-g++}
flags=(-std=c++17 -O1 -Wall -Wextra -Wno-cast-function-type -static)
# .rpgrt must cover 0x401000..0x4D0000, so the code starts above it (see host.cpp).
ruby "$here/font.rb" "$out/font.hpp"
"$cxx" "${flags[@]}" -I"$out" -Wl,--image-base,0x400000 -Wl,--section-start,.rpgrt=0x401000 -Wl,--section-start,.text=0x4D0000 \
  "$here/host.cpp" -o "$out/dynrpg-host.exe"
"$cxx" "${flags[@]}" -shared "$here/fixture.cpp" -o "$out/fixture.dll"
status=0
# A minimal environment: Wine can crash on variables inherited from a development shell.
log=$(cd "$out" && env -i HOME="$HOME" PATH="$PATH" WINEDEBUG=-all ${WINE-wine} ./dynrpg-host.exe fixture.dll \
  --new-game --set 2=3 --comment '@len v2, "four"' \
  --actor 2=Alex --sound cursor=Blip --comment '@hero 2' \
  --actor 1=Brian --monster 1=7 --condition actor:1=3 --condition monster:1=3 --switch 4=1 \
  --db 'item:2=Potion|Heals' --db term:1=Gold --hero map=9 --music battle=Fight \
  --message hi --message there --comment '@objects' | tr -d '\r') || status=$?
printf '%s\n' "$log"
expect() { grep -qF -- "$1" <<<"$log" || { echo "FAIL: missing '$1'" >&2; exit 1; }; }
# A whole line: a reply that merely starts alike must not pass.
line() { grep -qxF -- "$1" <<<"$log" || { echo "FAIL: missing line '$1'" >&2; exit 1; }; }
expect 'fixture: onStartup fixture system=1 testPlay=0'
expect 'stub: 4892AC'
expect 'fixture: stack balanced=1 result=0'
expect 'MessageBox: [fixture] hello'
expect 'fault: read of 00000000'
expect 'abandoned: onInitFinished'
expect 'patch: wrote code at 4A2328..'
expect 'variable 2 = 3'
expect 'variable 3 = 4'
expect 'fixture: hero Alex party 2'
expect 'sound: play Blip volume 100 speed 100 pan 50'
expect 'fixture: item Potion|Heals'
expect 'fixture: condition actor 1 monster 1'
expect 'fixture: hero map 9 term Gold'
expect 'fixture: line 10110 hi, 20110 there'
expect 'music: play Fight fade 0 volume 100 speed 100 pan 50'
expect 'actor 1 condition 3 = 1'
expect 'monster 1 condition 3 = 1'
expect 'switch 4 = on'
expect 'message 2: there'
expect 'done: 1 stubbed call(s), 1 fault(s)'
[ "$status" = 3 ] || { echo "FAIL: exit status $status, expected 3" >&2; exit 1; }

# test.bmp: 2x2, red and colour 0 above green and blue; colour 0 is see-through.
image() {
  printf 'BM\x4e\0\0\0\0\0\0\0\x46\0\0\0\x28\0\0\0\2\0\0\0\2\0\0\0\1\0\x8\0\0\0\0\0\x8\0\0\0\0\0\0\0\0\0\0\0\4\0\0\0\0\0\0\0'
  printf '\xff\xff\xff\0\0\0\xff\0\0\xff\0\0\xff\0\0\0\2\3\0\0\1\0\0\0'
}
image >"$out/test.bmp"
white=$(printf 'ffff%.0s' $(seq 76800))
black=$(printf '0000%.0s' $(seq 320))
# Its last numbers are the stats in all, of which 20 HP and 3 attack are differences.
hero='L 2 4 90 70 8 20 0 3 0 0 0 1 2 0 0 0 0 0 0 0 100 9 23 11 12 13'
# The engine's side of --serve: heroes outside the party, a rename, and CR LF between a comment's lines.
log=$(cd "$out" && printf '%s\n' R 'D 1 Alex' 'D 2 Brian' 'A 2 Zed' 'K 2 3 6' 'P 2' 'C 0 @len 5, n1' 'C 0 @len 6, n2' \
  'C 0 @lines two%0Athree%0Afour' . \
  "$hero" 'V 1 9' 'C 0 @stats 2' . N . 'T 1' . "I $white" 'T 1' . "U 2 $black" 'T 1' . 'T 0' 'T 0' . 'T 6' . 'T 0' . 'W 3' . 'O 3' . 'O 4' . |
  env -i HOME="$HOME" PATH="$PATH" WINEDEBUG=-all ${WINE-wine} ./dynrpg-host.exe --serve fixture.dll | tr -d '\r')
printf '%s\n' "$log"
expect $'\x01V 5 4'
expect $'\x01V 6 3'
expect 'fixture: 2 CR LF'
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

# What dynrpg-emu's own C runtime is compared with.
"${CC_I686:-i686-w64-mingw32-gcc}" -std=gnu99 -O1 -fno-builtin -Wall -shared -static-libgcc -s \
  -o "$out/runtime_fixture.dll" "$here/../dynrpg-emu/runtime_fixture.c"
rm -f "$out"/runtime.{txt,ini}
[ ! -d "$out/runtime.dir" ] || rmdir "$out/runtime.dir"
(cd "$out" && env -i HOME="$HOME" PATH="$PATH" WINEDEBUG=-all ${WINE-wine} ./dynrpg-host.exe \
  --serve runtime_fixture.dll </dev/null) | tr -d '\r' | diff "$here/../dynrpg-emu/runtime_fixture.txt" - ||
  { echo 'FAIL: the runtime answers differently' >&2; exit 1; }
echo 'dynrpg-host test: PASS'

source "$here/hooks_test.bash"
check_hooks "$out" env -i HOME="$HOME" PATH="$PATH" WINEDEBUG=-all ${WINE-wine} "$out/dynrpg-host.exe" --serve fixture.dll
