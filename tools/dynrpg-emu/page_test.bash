#!/usr/bin/env bash
# Checks under Node that the browser's DLL host answers like the native ones, whose test.bash scripts have filled the two directories.
# Usage: tools/dynrpg-emu/page_test.bash <dll-host.js> <dynrpg-emu dir> <rgss-dll-emu dir>
set -euo pipefail

src=$(cd "$(dirname "$0")" && pwd)
DLL_HOST_JS=$(realpath "$1")
export DLL_HOST_JS
dynrpg=$(realpath "$2") rgss=$(realpath "$3")
chmod +x "$src/page_host.mjs"

requests=$(printf '%s\n' R 'D 1 Alex' 'D 2 Brian' 'A 2 Zed' 'K 2 3' 'P 2' 'C 0 @len 5, n1' \
  'C 0 @lines two%0Athree%0Afour' 'C 0 @hero 2' 'C 0 @root 2' . N . 'W 3' . 'O 3' . 'O 4' .)
cd "$dynrpg"
diff <(./dynrpg-emu --serve fixture.dll <<<"$requests") <(DLL_HOST_KIND=dynrpg "$src/page_host.mjs" --serve fixture.dll <<<"$requests")

export DLL_HOST_KIND=rgss
requests=$(printf '%s\n' 'X fixture Add l i2 i40' 'X System/Fixture.DLL Upcase l p68656c6c6f00 i5' 'X fixture Count p' 'X fixture Count p' \
  'X fixture Length l i0' 'X fixture Negate l i7' 'X fixture Crash l' 'X fixture Add l i1 i1' 'X user32 MessageBoxA l i0')
cd "$rgss"
diff <(./rgss-dll-emu --serve fixture.dll <<<"$requests") <("$src/page_host.mjs" --serve fixture.dll <<<"$requests")
# Ruby extensions, where the host asks the engine back in the middle of a call.
ruby "$src/../rgss-dll-host/engine_check.rb" "$rgss" "$src/page_host.mjs"
RUBY18=1 RGSS_DLL_OFFSETS=341F0=rb_obj_ivar_get,34230=rb_obj_ivar_set,89CC0=rb_ary_entry,365B0=rb_str_new2 \
  ruby "$src/../rgss-dll-host/engine_check.rb" "$rgss" "$src/page_host.mjs"
echo 'browser DLL host test: PASS'
