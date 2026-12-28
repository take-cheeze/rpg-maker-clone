#!/usr/bin/env bash
# Builds the Maix Amigo libmruby.a and include/ tree on nfcxx's mrbbc: the RPG2000/2003 closed world (mruby-lcf, mruby-rgss, mruby-rpg2k) lowered to C with
# 64-bit values, the mrbbc runtime, mruby_compat and the gems' natives, all built for the K210.
#
# Usage: scripts/maix/mruby_build.bash BUILD_DIR
# Writes BUILD_DIR/maix/lib/libmruby.a and BUILD_DIR/maix/include (MAIX_MRUBY_BUILD_DIR is BUILD_DIR/maix).
# Needs ruby, a host C++ compiler and PlatformIO's Kendryte toolchain (or riscv64-unknown-elf-gcc on PATH).
set -euo pipefail

if [ $# -ne 1 ]; then
  echo "usage: $0 BUILD_DIR" >&2
  exit 2
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
mkdir -p "$1"
build_dir="$(cd "$1" && pwd)"
nfcxx="${NFCXX_DIR:-$root/3rd/nfcxx}"
rt="$nfcxx/tests/mrbbc/runtime"
compat="$rt/mruby_compat"
# the program's presym table (scripts/mrbbc/gen_presym.rb); every unit that includes mruby_compat must see this one
presym="$root/scripts/mrbbc/include"

out="$build_dir/maix"
work="$build_dir/mrbbc"
mkdir -p "$out/lib" "$out/include" "$work/gen"

# The compiler the firmware links with.
pio_bin="${PLATFORMIO_CORE_DIR:-$HOME/.platformio}/packages/toolchain-kendryte210/bin"
# Named by path, not put on PATH: the toolchain also ships a GNU Make 4.2, which crashes on Naraku's makefile.
cross="$pio_bin/riscv64-unknown-elf-"
[ -x "${cross}gcc" ] || cross=riscv64-unknown-elf-
CC="${cross}gcc"
CXX="${cross}g++"
AR="${cross}ar"
# The K210 ABI of platform-kendryte210's _bare.py. -fno-exceptions: the Kendryte link drops .eh_frame, and the runtime
# raises with longjmp (mruby_compat without NFCX_MRUBY_CXX_EXCEPTION).
CPU="-mcmodel=medany -mabi=lp64f -march=rv64imafc"
COMMON="$CPU -Os -fno-ident -fmerge-all-constants -ffunction-sections -fdata-sections -DMRBBC_VALUE=8 -DMRBBC_GC_CONSERVATIVE=1 -DRPGMAKER_MRBBC=1 -DMAIX_BUILD"
CXXFLAGS="$COMMON -std=gnu++17 -fno-exceptions -fno-rtti -fno-threadsafe-statics -D_GLIBCXX_USE_C99_STDIO=1"

# 1. mrbbc_lower on the host.
lower="$work/mrbbc_lower"
src="$nfcxx/tools/mrbbc"
if [ ! -x "$lower" ] || [ -n "$(find "$src" -newer "$lower" -name '*.[ch]pp' | head -n 1)" ]; then
  c++ -std=c++17 -O2 -I"$src" -o "$lower" "$src/mrb_rite.cpp" "$src/mrb_lower.cpp" "$src/mrbbc_lower_main.cpp"
fi

# 2. Generated tables: cp932, the Shinonome font, the ROM schema (LCF_ROM_SCHEMA, as scripts/wio/mrbbc_mruby.bash).
export cp932_table="${cp932_table:-$root/data/unicode-mappings/bestfit932.txt}"
export jis0208_table="${jis0208_table:-$root/data/unicode-mappings/JIS0208.TXT}"
[ -s "$work/gen/cp932.cc" ] || (cd "$work/gen" && ruby "$root/mruby-lcf/cp932_to_unicode.rb")
[ -s "$work/gen/shinonome.cxx" ] || (cd "$work/gen" && ruby "$root/mruby-rgss/gen_shinonome_data.rb")
schema_gen=("$root/mruby-lcf/gen_schema_rom.rb" "$root/mruby-lcf/mrblib/schema.rb" "$root/mruby-lcf/mrblib/lcf.rb")
ruby "${schema_gen[@]}" --rb "$work/gen/schema_handles.rb"
cmp -s "$work/gen/schema_handles.rb" "$root/mruby-lcf/mrblib_rom/schema.rb" || {
  echo "error: mruby-lcf/mrblib_rom/schema.rb is stale (see gen_schema_rom.rb)" >&2
  exit 1
}
ruby "${schema_gen[@]}" --cc "$work/gen/schema_rom.cc"

# 3. Lower the world and emit C.
mrbc="${MRBC:-$nfcxx/bc2cpp/tools/mrbc_rb/bin/mrbc_rb}"
ruby -e '
  root, nfcxx, mrbc, lower, work = ARGV
  require "#{root}/scripts/mrbbc/world"
  # Enumerable is Ruby (scripts/mrbbc/mrblib), without Enumerable#hash as in the Wio and desktop builds. mrbbc has a
  # builtin WeakRef, so mruby-rpg2k/mrblib/weakref.rb (the shim for builds without one) stays out (scripts/mrbbc/desktop.rb).
  enum_rb = "#{work}/enum.rb"
  File.write(enum_rb, File.read("#{root}/scripts/mrbbc/mrblib/enum.rb").sub(/\n  def hash\n.*?\n  end\n/m, "\n"))
  files = [enum_rb] + closed_world_mrblib_srcs(root).reject { |p| p.end_with?("/mruby-rpg2k/mrblib/weakref.rb") }
  # Code shares the SRAM with the heap, which has no room for a regular expression engine (1.6 MB).
  files.map! { |p| p.end_with?("/game/maniac_regexp.rb") ? "#{root}/mruby-rpg2k/mrblib_limited/maniac_regexp_off.rb" : p }
  src = Dir.glob("#{root}/{mruby-lcf,mruby-rgss,mruby-rpg2k}/src/**/*.{c,cpp,cxx,h,hxx}").map { |f| File.read(f) }.join("\n")
  natives = src.scan(/mrb_define_(?:method|class_method|module_function|singleton_method)\s*\([^,]+,\s*[^,]+,\s*"([^"]+)"/).flatten
  natives += src.scan(/mrb_define_alias\s*\([^,]+,\s*[^,]+,\s*"([^"]+)"/).flatten
  { "" => "", "_Q" => "?", "_B" => "!", "_E" => "=" }.each do |macro, suffix|
    natives += src.scan(/MRB_MT_ENTRY\([^,]+,\s*MRB_SYM#{macro}\(([^)]+)\)/).flatten.map { |s| s + suffix }
  end
  # IO methods the world calls on File objects, as in scripts/wio/mrbbc_mruby.bash
  natives += %w[initialize string read write puts print printf pos pos= rewind seek eof? size length string= close closed?
                readchar getc readbyte getbyte each_byte lines each_line ungetc <<]
  natives = (natives.uniq - %w[new]).sort
  # --prune-uncalled keeps what C may call by name: the string literals and MRB_SYMs of the gems, the firmware and the runtime
  rt = "#{nfcxx}/tests/mrbbc/runtime"
  csrc = src + Dir.glob(["#{root}/app/wio/src/maix_*.{cxx,h}", "#{root}/include/maix.hxx", "#{rt}/{*.c,*.h,mruby_compat/*}",
                         "#{root}/scripts/mrbbc/include/*.h"]).select { |f| File.file?(f) }.map { |f| File.read(f) }.join("\n")
  keep = csrc.scan(/"([A-Za-z_][A-Za-z0-9_]*[?!=]?)"/).flatten
  { "" => "", "_Q" => "?", "_B" => "!", "_E" => "=" }.each do |macro, suffix|
    keep += csrc.scan(/MRB_[IOS]?SYM#{macro}\((\w+)\)/).flatten.map { |s| s + suffix }
  end
  File.write("#{work}/keep_names.txt", keep.uniq.sort.join("\n") + "\n")
  system(mrbc, "-o", "#{work}/world.mrb", *files) || abort("mrbc failed")
  # mruby-time is not in the world: Time is a NameError, which the engine rescues.
  entries = %w[initialize/1 main_loop/0 current_scene_name/0].map { |name| "--entry-point=RPG2k##{name}" }
  # The code is loaded into the 8 MB of SRAM with the heap, so the world is lowered for size as on the Wio: no inline
  # caches, no versioned or inlined fast paths, shared and flat dispatch.
  size = %w[--no-ic --no-ver-loops --no-ver-regions --no-enter-inline --no-rt-direct --shared-dispatch --flat-dispatch
            --no-flt-inline --no-mul-inline --no-live-roots --sym-ids]
  args = entries + %w[--value=8 --pointer=8 --without-gem=mruby-time --prune-uncalled] + size +
         ["--keep-names=#{work}/keep_names.txt"] + natives.map { |n| "--native-method=#{n}" } + ["#{work}/world.mrb"]
  ir = IO.popen([lower, *args], &:read)
  abort("mrbbc_lower failed") unless $?.success?
  File.write("#{work}/world.ir", ir)
' "$root" "$nfcxx" "$mrbc" "$lower" "$work"
ruby "$nfcxx/scripts/pathb-c-emit.rb" "$work/world.ir" > "$work/world.c"

# 4. The runtime this world needs: only the builtins it calls (mrbbc-used-builtins.rb), newlib's libm, and Naraku only
# when the world names Regexp, URI or grapheme_clusters (as scripts/wio/mrbbc_mruby.bash).
ruby "$nfcxx/scripts/mrbbc-used-builtins.rb" "$work/world.ir" "$rt" > "$work/mrbbc_used.h"
# mruby's strings and ENV, as the desktop's (scripts/mrbbc/desktop.rb)
RT_FLAGS=(-DMRBBC_ENC_MRUBY=1 -DMRBBC_ENV_WRITABLE=1 -DMRBBC_HOST_IO=1 -DMRBBC_SEPARATE_GEMS=1 -DMRBBC_CRMATH=0 -include "$work/mrbbc_used.h")
rm -rf "$work/rx_objs"
mkdir -p "$work/rx_objs"
if grep -qE '\(string "(Regexp|URI|grapheme_clusters)\\000"\)' "$work/world.ir"; then
  # Naraku for the target. -fno-pic: its Makefile asks for -fPIC, which a static firmware has no use for.
  rx_out=$(CC="$CC" AR="$AR" CFLAGS="-Os $CPU -ffunction-sections -fdata-sections -fno-pic" \
    "$rt/naraku.sh" "$work/naraku")
  RT_FLAGS+=(-I"$(printf '%s\n' "$rx_out" | sed -n 1p)")
  # its members repeat base names, which `ar x` would overwrite: the objects come from its build tree
  find "$work/naraku/naraku/build/static" -name '*.o' -print | while read -r o; do
    rel=${o#"$work/naraku/naraku/build/static/"}
    cp "$o" "$work/rx_objs/rx_${rel//\//_}"
  done
else
  RT_FLAGS+=(-DMRBBC_NO_REGEXP=1)
fi

# 5. The firmware's gem entry points (src/main.cxx's two-step, as on the desktop and the Wio).
cat > "$work/mrbbc_maix_init.c" << 'EOF'
#include "mruby_c.h"
void mrb_mruby_lcf_gem_init(mrb_state *M);
void mrb_mruby_rgss_gem_init(mrb_state *M);
void mrb_mruby_rpg2k_gem_init(mrb_state *M);
void mrb_irep_0(MV *ret);

void rpg_maker_init_shared_gems(mrb_state *M) {
  mrb_mruby_lcf_gem_init(M);
  mrb_mruby_rgss_gem_init(M);
}

void rpg_maker_init_rpg2k_gem(mrb_state *M) {
  MV ret = mrb_nil_value();
  mrb_mruby_rpg2k_gem_init(M);
  mrb_irep_0(&ret);
}
EOF

# 6. Compile and archive.
INC=(-I"$compat" -I"$presym" -I"$root/include" -I"$root/3rd/uni-algo/include" -I"$root/3rd/stb" -I"$work/gen"
  -I"$root/mruby-lcf/src" -I"$root/mruby-rgss/src" -I"$root/mruby-rpg2k/src" -DLCF_ROM_SCHEMA)
OBJS=()
cc_c() {
  local src_c="$1" obj
  obj="$work/$(basename "${1%.*}").o"
  shift
  $CC $COMMON -std=gnu99 "$@" -c "$src_c" -o "$obj"
  OBJS+=("$obj")
}
# The runtime is every frame's hot path: -O2 over COMMON's -Os, as the PSP build.
cc_c "$rt/mrbrt.c" "${RT_FLAGS[@]}" -O2
# The host layer: newlib's calls (app/wio/mrbbc/files.c), which maix_embed.cxx and maix_sd_syscalls.cxx serve, over the
# runtime's weak defaults. One object, so the archive member a reference pulls in has the newlib ones.
$CC $COMMON -std=gnu99 -I"$rt" -c "$rt/mrbrt_host_default.c" -o "$work/host_default.o"
$CC $COMMON -std=gnu99 -I"$rt" -c "$root/app/wio/mrbbc/files.c" -o "$work/files.o"
"${CC%gcc}ld" -r "$work/files.o" "$work/host_default.o" -o "$work/host.o"
OBJS+=("$work/host.o")
cc_c "$work/mrbbc_maix_init.c" -I"$compat" -I"$presym"
cc_c "$work/world.c" -I"$rt"
CXX_SRCS=(
  "$compat/mruby_c.cpp"
  "$root/mruby-lcf/src/lcf.cxx"
  "$work/gen/cp932.cc"
  "$work/gen/schema_rom.cc"
  "$root/mruby-rpg2k/src/rgss_ext.cxx"
  "$root/mruby-rgss/src/lib.cxx"
  "$root/mruby-rgss/src/audio.cxx"
  "$root/mruby-rgss/src/gfx_own.cxx"
  "$root/mruby-rgss/src/default_font.cxx"
  "$root/mruby-rgss/src/font.cxx"
  "$root/mruby-rgss/src/log_bridge.cxx"
  "$root/mruby-rgss/src/profiler.cxx"
  "$root/mruby-rgss/src/input_bridge.cxx"
  "$root/mruby-rgss/src/terminal.cxx"
  "$root/mruby-rgss/src/tts_off.cxx"
  "$root/mruby-rgss/src/window_title.cxx"
  "$work/gen/shinonome.cxx"
)
for f in "${CXX_SRCS[@]}"; do
  obj="$work/$(basename "${f%.*}").o"
  $CXX $CXXFLAGS "${INC[@]}" -c "$f" -o "$obj"
  OBJS+=("$obj")
done
for o in "$work"/rx_objs/*.o; do
  [ -e "$o" ] && OBJS+=("$o")
done
rm -f "$out/lib/libmruby.a"
"$AR" rcs "$out/lib/libmruby.a" "${OBJS[@]}"

# 7. The headers the firmware compiles against: mruby_compat's, with mrbrt.h pinned to the value layout and collector
# mode built above (the firmware does not pass those -D flags).
rm -rf "$out/include"
mkdir -p "$out/include"
cp -r "$compat"/* "$out/include/"
[ -e "$compat/nfcx_presym.h" ] || cp "$presym/nfcx_presym.h" "$out/include/"
{
  printf '#ifndef MRBBC_VALUE\n#define MRBBC_VALUE 8\n#endif\n#ifndef MRBBC_GC_CONSERVATIVE\n#define MRBBC_GC_CONSERVATIVE 1\n#endif\n'
  printf '#ifndef RPGMAKER_MRBBC\n#define RPGMAKER_MRBBC 1\n#endif\n'
  cat "$rt/mrbrt.h"
} > "$out/include/mrbrt.h"
sed -i 's|#include "../mrbrt.h"|#include "mrbrt.h"|' "$out/include"/*.h
echo "built $out/lib/libmruby.a"
