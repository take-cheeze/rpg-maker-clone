#!/usr/bin/env bash
# Engine units compiled from this checkout's sources as they are and driven through nfcxx's mrbbc compatibility layer
# (NFCXX_DIR, default 3rd/nfcxx): RGSS::Profiler (mruby-rgss/src/profiler.cxx) and the LCF gem's CP932 codec
# (mruby-lcf/src/lcf.cxx).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
rpg=$(cd "$here/../../.." && pwd)
rt=${NFCXX_DIR:-$rpg/3rd/nfcxx}/tests/mrbbc/runtime
onig_out=$("$rt/onigmo.sh") || exit 1
onig_inc=$(printf '%s\n' "$onig_out" | sed -n 1p)
onig_lib=$(printf '%s\n' "$onig_out" | sed -n 2p)
work=${TMPDIR:-/tmp}/engine-units.$$
mkdir -p "$work"
trap 'rm -rf "$work"' EXIT
cxx=${CXX:-g++}
inc="-I$rt/mruby_compat -I$rpg/scripts/mrbbc/include -I$rt -I$rpg/include -I$rpg/mruby-rgss/src -I$rpg/mruby-lcf/src -I$rpg/3rd/uni-algo/include -I$rpg/3rd/stb"
gen=$work/gen; mkdir -p "$gen"
# the generated tables of the engine (bestfit932 and the shinonome font) come from the checkout's data
(cd "$gen" && cp932_table=$rpg/data/unicode-mappings/bestfit932.txt ruby "$rpg/mruby-lcf/cp932_to_unicode.rb" >/dev/null)
"$cxx" -std=c++17 -c -w $inc "$rpg/mruby-rgss/src/profiler.cxx" -o "$work/profiler.o"
"$cxx" -std=c++17 -c -w $inc -I"$gen" "$rpg/mruby-lcf/src/lcf.cxx" -o "$work/lcf.o"
"$cxx" -std=c++17 -c -w -I"$gen" "$gen/cp932.cc" -o "$work/cp932.o"
cc -std=c99 -w -DMRBBC_VALUE=8 -DMRBBC_GC_CONSERVATIVE=1 -I"$onig_inc" -c "$rt/mrbrt.c" -o "$work/mrbrt.o"
"$cxx" -std=c++17 -w $inc -c "$here/engine_profiler_driver.cpp" -o "$work/prof_driver.o"
"$cxx" -std=c++17 -w $inc -c "$here/engine_lcf_driver.cpp" -o "$work/lcf_driver.o"
"$cxx" "$work/prof_driver.o" "$work/profiler.o" "$work/mrbrt.o" "$onig_lib" -lm -o "$work/profiler_check"
"$cxx" "$work/lcf_driver.o" "$work/lcf.o" "$work/cp932.o" "$work/mrbrt.o" "$onig_lib" -lm -o "$work/lcf_check"
"$work/profiler_check"
"$work/lcf_check"
echo "engine units: the profiler and the LCF codec run as their sources say"
