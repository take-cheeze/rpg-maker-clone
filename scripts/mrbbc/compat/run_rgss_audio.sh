#!/usr/bin/env bash
# The RGSS Audio module (mruby-rgss/src/audio.cxx) compiled against nfcxx's mrbbc compatibility layer (NFCXX_DIR, default
# 3rd/nfcxx) and driven through its ROM method table: RGSS::Audio's primitives answer.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
rpg=$(cd "$here/../../.." && pwd)
rt=${NFCXX_DIR:-$rpg/3rd/nfcxx}/tests/mrbbc/runtime
naraku_out=$("$rt/naraku.sh") || exit 1
naraku_inc=$(printf '%s\n' "$naraku_out" | sed -n 1p)
naraku_lib=$(printf '%s\n' "$naraku_out" | sed -n 2p)
work=${TMPDIR:-/tmp}/rgss-audio.$$
mkdir -p "$work"
trap 'rm -rf "$work"' EXIT
cxx=${CXX:-g++}
"$cxx" -std=c++17 -w -I"$rt/mruby_compat" -I"$rpg/scripts/mrbbc/include" -I"$rt" -I"$rpg/include" -I"$rpg/mruby-rgss/src" \
  -c "$rpg/mruby-rgss/src/audio.cxx" -o "$work/audio.o"
"$cxx" -std=c++17 -w -I"$rt/mruby_compat" -I"$rpg/scripts/mrbbc/include" -I"$rt" -I"$rpg/include" -I"$rpg/mruby-rgss/src" \
  -c "$here/rgss_audio_driver.cpp" -o "$work/driver.o"
cc -std=c99 -w -DMRBBC_VALUE=8 -DMRBBC_GC_CONSERVATIVE=1 -I"$naraku_inc" -c "$rt/mrbrt.c" -o "$work/mrbrt.o"
"$cxx" "$work/driver.o" "$work/audio.o" "$work/mrbrt.o" "$naraku_lib" -lm -o "$work/driver"
"$work/driver"
