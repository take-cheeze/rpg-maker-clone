#!/usr/bin/env bash
# Builds dynrpg-emu and runs it against dynrpg-host's test plugin. Needs gcc,
# g++, the 3rd/tiny386 submodule and the i686 MinGW compiler for the plugin.
# Usage: tools/dynrpg-emu/test.bash [build-dir]
set -euo pipefail

src=$(cd "$(dirname "$0")" && pwd)
out=${1:-$(mktemp -d)}
mkdir -p "$out"

"$src/build.bash" "$out"
"${MINGW_CXX:-i686-w64-mingw32-g++}" -std=c++17 -O1 -Wall -shared -static -s \
  -o "$out/fixture.dll" "$src/../dynrpg-host/fixture.cpp"

# The same plugin, translated ahead of time.
"$src/build.bash" "$out/translated" "$out/fixture.dll"

# The requests dynrpg-host's test sends, plus the fixture's commands that play
# sounds and read the database.
requests=$(printf '%s\n' R 'D 1 Alex' 'D 2 Brian' 'A 2 Zed' 'K 2 3' 'P 2' 'C 0 @len 5, n1' 'C 0 @len 6, n2' \
  'C 0 @lines two%0Athree%0Afour' 'C 0 @hero 2' 'C 0 @root 2' . N . 'W 3' . 'O 3' . 'O 4' .)
log=$(cd "$out" && ./dynrpg-emu --serve fixture.dll <<<"$requests")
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
# Translated code must answer the same, and in check mode agree with the
# interpreter after every block.
rm -f "$out"/Save??.dyn
translated=$(cd "$out" && DYNRPG_AOT_CHECK=1 translated/dynrpg-emu --serve fixture.dll <<<"$requests")
[ "$translated" = "$log" ] || { echo 'FAIL: translated code answers differently' >&2; exit 1; }
echo 'dynrpg-emu test: PASS'
