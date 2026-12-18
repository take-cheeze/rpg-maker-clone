#!/usr/bin/env bash
# Engine units compiled from this checkout's sources as they are and driven through nfcxx's mrbbc compatibility layer
# (NFCXX_DIR, default 3rd/nfcxx): RGSS::Profiler (mruby-rgss/src/profiler.cxx) and the LCF gem's CP932 codec
# (mruby-lcf/src/lcf.cxx), and its ROM schema tables (ROM_SCHEMA, as the mrbbc Wio build reads LCF::Schema).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
rpg=$(cd "$here/../../.." && pwd)
rt=${NFCXX_DIR:-$rpg/3rd/nfcxx}/tests/mrbbc/runtime
naraku_out=$("$rt/naraku.sh") || exit 1
naraku_inc=$(printf '%s\n' "$naraku_out" | sed -n 1p)
naraku_lib=$(printf '%s\n' "$naraku_out" | sed -n 2p)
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
cc -std=c99 -w -DMRBBC_VALUE=8 -DMRBBC_GC_CONSERVATIVE=1 -I"$naraku_inc" -c "$rt/mrbrt.c" -o "$work/mrbrt.o"
"$cxx" -std=c++17 -w $inc -c "$here/engine_profiler_driver.cpp" -o "$work/prof_driver.o"
"$cxx" -std=c++17 -w $inc -c "$here/engine_lcf_driver.cpp" -o "$work/lcf_driver.o"
"$cxx" "$work/prof_driver.o" "$work/profiler.o" "$work/mrbrt.o" "$naraku_lib" -lm -o "$work/profiler_check"
"$cxx" "$work/lcf_driver.o" "$work/lcf.o" "$work/cp932.o" "$work/mrbrt.o" "$naraku_lib" -lm -o "$work/lcf_check"
"$work/profiler_check"
"$work/lcf_check"
ruby "$rpg/mruby-lcf/gen_schema_rom.rb" "$rpg/mruby-lcf/mrblib/schema.rb" "$rpg/mruby-lcf/mrblib/lcf.rb" --cc "$gen/schema_rom.cc"
"$cxx" -std=c++17 -c -w $inc -I"$gen" -DLCF_ROM_SCHEMA "$rpg/mruby-lcf/src/lcf.cxx" -o "$work/lcf_rom.o"
"$cxx" -std=c++17 -c -w $inc "$gen/schema_rom.cc" -o "$work/schema_rom.o"
"$cxx" -std=c++17 -w $inc -c "$here/engine_rom_schema_driver.cpp" -o "$work/rom_driver.o"
"$cxx" "$work/rom_driver.o" "$work/lcf_rom.o" "$work/schema_rom.o" "$work/cp932.o" "$work/mrbrt.o" "$naraku_lib" -lm -o "$work/rom_check"
# a small threshold: the collector runs while the Strings and Arrays of the tables are being built and kept
MRBBC_GC_THRESHOLD=2048 "$work/rom_check" > "$work/rom.txt"
ruby "$here/rom_schema_dump.rb" > "$work/schema.txt"
diff "$work/schema.txt" "$work/rom.txt" > "$work/rom.diff" || { head -20 "$work/rom.diff"; echo "FAIL ROM schema"; exit 1; }
echo "ok   ROM schema: $(wc -l < "$work/rom.txt") pairs as schema.rb has them"
echo "engine units: the profiler and the LCF codec run as their sources say"
