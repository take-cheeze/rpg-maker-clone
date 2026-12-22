#!/usr/bin/env bash
# Builds the host and the fixture plugin, runs one against the other and checks the report.
# Needs g++-mingw-w64-i686 and, off Windows, wine with 32-bit support.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$(mktemp -d)}
mkdir -p "$out"
cxx=${CXX_I686:-i686-w64-mingw32-g++}
flags=(-std=c++17 -O1 -Wall -Wextra -Wno-cast-function-type -static)
# .rpgrt must cover 0x401000..0x4D0000, so the code starts above it (see host.cpp).
"$cxx" "${flags[@]}" -Wl,--image-base,0x400000 -Wl,--section-start,.rpgrt=0x401000 -Wl,--section-start,.text=0x4D0000 \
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
expect 'fixture: onStartup fixture system=1 testPlay=0'
expect 'stub: 4684C0'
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

# The engine's side of --serve: heroes outside the party, a rename, and CR LF between a comment's lines.
log=$(cd "$out" && printf '%s\n' R 'D 1 Alex' 'D 2 Brian' 'A 2 Zed' 'K 2 3' 'P 2' 'C 0 @len 5, n1' 'C 0 @len 6, n2' \
  'C 0 @lines two%0Athree%0Afour' . 'W 3' . 'O 3' . 'O 4' . |
  env -i HOME="$HOME" PATH="$PATH" WINEDEBUG=-all ${WINE-wine} ./dynrpg-host.exe --serve fixture.dll | tr -d '\r')
printf '%s\n' "$log"
expect $'\x01V 5 4'
expect $'\x01V 6 3'
expect 'fixture: 2 CR LF'
expect "fixture: load 3 'kept'"
expect "fixture: load 4 ''"
echo 'dynrpg-host test: PASS'
