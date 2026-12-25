#!/usr/bin/env bash
# Builds rgss-dll-emu and the fixture DLLs and checks the calls the engine makes (needs ruby). With RGSS_DLL_TEST_WINE=1 also builds
# rgss-dll-host.exe and checks it under Wine. Needs gcc, g++, the 3rd/tiny386 submodule and g++-mingw-w64-i686.
# Usage: tools/rgss-dll-host/test.bash [build-dir]
set -euo pipefail

src=$(cd "$(dirname "$0")" && pwd)
out=${1:-$(mktemp -d)}
mkdir -p "$out"
out=$(cd "$out" && pwd)
cxx=${MINGW_CXX:-i686-w64-mingw32-g++}

EMU_MAIN=$src/emu.cpp EMU_NAME=rgss-dll-emu "$src/../dynrpg-emu/build.bash" "$out"
"$cxx" -std=c++17 -O1 -Wall -shared -static -s -Wl,--kill-at -o "$out/fixture.dll" "$src/fixture.cpp"

# "hello" and a 3-byte buffer as hex; 4294967289 is -7.
requests=$(printf '%s\n' 'X fixture Add l i2 i40' 'X System/Fixture.DLL Upcase l p68656c6c6f00 i5' \
  'X fixture Count p' 'X fixture Count p' 'X fixture Length l p616263' 'X fixture Length l i0' \
  'X fixture Negate l i7' 'X fixture Crash l' 'X fixture Add l i1 i1' 'X fixture Missing l' \
  'X user32 MessageBoxA l i0')
check() {
  local log=$1
  printf '%s\n' "$log"
  local replies
  replies=$(grep -a $'^\x01' <<<"$log" | tr -d '\001' | tr '\n' ' ')
  # The fault's own wording differs between the two hosts.
  replies=$(sed -E 's/E [^.]*\. /E . /' <<<"$replies")
  local want='R 42 . B 0 48454c4c4f00 R 5 . R p636f756e742031 . R p636f756e742032 . R 3 . R 4294967295 . R 4294967289 . E . R 2 . U . U . '
  [ "$replies" = "$want" ] || { printf 'FAIL: replies\n got: %s\nwant: %s\n' "$replies" "$want" >&2; exit 1; }
  grep -aqF 'fixture: negate 7' <<<"$log" || { echo 'FAIL: the DLL output is missing' >&2; exit 1; }
}
check "$(cd "$out" && ./rgss-dll-emu --serve fixture.dll <<<"$requests")"

# Every kind of translated arithmetic answers as the interpreter does, and in check mode agrees with it block by block.
"${MINGW_CC:-i686-w64-mingw32-gcc}" -O1 -Wall -ffloat-store -shared -static -s -Wl,--kill-at -o "$out/arithmetic.dll" "$src/arithmetic.c"
EMU_MAIN=$src/emu.cpp EMU_NAME=rgss-dll-emu "$src/../dynrpg-emu/build.bash" "$out/translated" "$out/arithmetic.dll"
sums=$(printf 'X arithmetic Arithmetic l i%s\n' 0 1 2 3 4; printf 'X arithmetic Divide l i%s\n' '-7 i2' '1 i0' '7 i-2'; echo 'X arithmetic Patch l')
interpreted=$(cd "$out" && ./rgss-dll-emu --serve arithmetic.dll <<<"$sums")
[ "$(grep -c $'^\x01R ' <<<"$interpreted")" = 8 ] || { printf 'FAIL: arithmetic\n%s\n' "$interpreted" >&2; exit 1; }
grep -qxF $'\x01R 11123' <<<"$interpreted" || { echo 'FAIL: code that changes itself' >&2; exit 1; }
for checking in '' 1; do
  translated=$(cd "$out" && env ${checking:+DYNRPG_AOT_CHECK=1} translated/rgss-dll-emu --serve arithmetic.dll <<<"$sums")
  [ "$translated" = "$interpreted" ] || { echo 'FAIL: translated arithmetic answers differently' >&2; exit 1; }
done

# Ruby extensions: the engine's own Win32API, under CRuby, against the emulator.
cc=${MINGW_CC:-i686-w64-mingw32-gcc}
{ echo 'LIBRARY msvcrt-ruby191.dll'; echo EXPORTS; grep -o 'rb_[a-zA-Z0-9_]*\|ruby_x[a-z]*' "$src/ext_fixture.c" | sort -u; } >"$out/ruby.def"
"${MINGW_DLLTOOL:-i686-w64-mingw32-dlltool}" -d "$out/ruby.def" -l "$out/libmsvcrt-ruby191.a"
"$cc" -O1 -Wall -shared -static -s -o "$out/ext_fixture.so" "$src/ext_fixture.c" "$out/libmsvcrt-ruby191.a"
"$cxx" -std=c++17 -O1 -Wall -shared -static -s -o "$out/rgss_fixture.dll" "$src/rgss_fixture.cpp"
ruby "$src/engine_check.rb" "$out" "$out/rgss-dll-emu"
# The same for Ruby 1.8 (RGSS1): the 1.8 object layout, and offsets given for an RGSS DLL that has no table.
sed 's/ruby191/ruby18/' "$out/ruby.def" >"$out/ruby18.def"
echo ruby_errinfo DATA >>"$out/ruby18.def"
"${MINGW_DLLTOOL:-i686-w64-mingw32-dlltool}" -d "$out/ruby18.def" -l "$out/libmsvcrt-ruby18.a"
"$cc" -O1 -Wall -DRUBY18 -shared -static -s -o "$out/ext_fixture18.so" "$src/ext_fixture.c" "$out/libmsvcrt-ruby18.a"
RUBY18=1 RGSS_DLL_OFFSETS=341F0=rb_obj_ivar_get,34230=rb_obj_ivar_set,89CC0=rb_ary_entry,365B0=rb_str_new2 \
  ruby "$src/engine_check.rb" "$out" "$out/rgss-dll-emu"

if [ -n "${RGSS_DLL_TEST_WINE-}" ]; then
  "$cxx" -std=c++17 -O1 -Wall -Wextra -static -o "$out/rgss-dll-host.exe" "$src/host.cpp"
  # A minimal environment: Wine can crash on variables inherited from a development shell.
  check "$(cd "$out" && env -i HOME="$HOME" PATH="$PATH" WINEDEBUG=-all ${WINE-wine} ./rgss-dll-host.exe --serve fixture.dll \
    <<<"$requests" | tr -d '\r')"
  # What the engine's own stand-ins are compared with (scripts/rpgxp/win32_check.rb).
  "$cc" -std=gnu99 -O1 -Wall -s -o "$out/win32_reference.exe" "$src/win32_reference.c" -lgdi32 -lrpcrt4 -lole32
  rm -rf "$out/reference" && mkdir "$out/reference"
  (cd "$out/reference" && env -i HOME="$HOME" PATH="$PATH" WINEDEBUG=-all ${WINE-wine} ../win32_reference.exe) | tr -d '\r' |
    diff "$src/win32_reference.txt" - || { echo 'FAIL: Windows answers differently' >&2; exit 1; }
fi
echo 'rgss-dll-host test: PASS'
