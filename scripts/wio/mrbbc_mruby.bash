#!/usr/bin/env bash
# Builds the Wio libmruby.a and include/ tree using nfcxx's mrbbc C99 backend
# (--value=4 --pointer=4 --no-ic) and mruby_compat runtime (WIO_MRBBC=1).
#
# Usage: scripts/wio/mrbbc_mruby.bash BUILD_DIR [COLON_SEPARATED_ARDUINO_INCLUDES]
set -euo pipefail

if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  echo "usage: $0 BUILD_DIR [ARDUINO_INCLUDES]" >&2
  exit 2
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
build_dir="$1"
arduino_inc="${2:-}"
nfcxx="${NFCXX_DIR:-$root/3rd/nfcxx}"
unialgo_dir="${UNIALGO_DIR:-$root/3rd/uni-algo}"
stb_dir="${STB_DIR:-$root/3rd/stb}"
rt="$nfcxx/tests/mrbbc/runtime"
compat="$rt/mruby_compat"
wio_out="$build_dir/wio"
work="$build_dir/mrbbc"
presym="$work/presym"
mkdir -p "$wio_out/lib" "$wio_out/include" "$work/gen_lcf" "$work/gen_rgss" "$presym"
NFCXX_DIR="$nfcxx" ruby "$root/scripts/mrbbc/gen_presym.rb" "$presym/nfcx_presym.h"

# MRBBC_TARGET=xtensa: an ESP32 (XTENSA_CHIP, default esp32s3; scripts/cardputer/build.bash); gcc builds the world too, as clang has no Xtensa.
target="${MRBBC_TARGET:-arm}"
if [ "$target" = xtensa ]; then
  CC="${CC_XTENSA:-xtensa-${XTENSA_CHIP:-esp32s3}-elf-gcc}"
  CXX="${CXX_XTENSA:-xtensa-${XTENSA_CHIP:-esp32s3}-elf-g++}"
  AR="${AR_XTENSA:-xtensa-${XTENSA_CHIP:-esp32s3}-elf-ar}"
  OBJDUMP="${OBJDUMP_XTENSA:-xtensa-${XTENSA_CHIP:-esp32s3}-elf-objdump}"
elif [ "$target" = riscv ]; then
  # MRBBC_TARGET=riscv: an ESP32-C5 (RISC-V; scripts/cardputer/build.bash), with ESP-IDF's riscv32 gcc.
  CC="${CC_RISCV:-riscv32-esp-elf-gcc}"
  CXX="${CXX_RISCV:-riscv32-esp-elf-g++}"
  AR="${AR_RISCV:-riscv32-esp-elf-ar}"
  OBJDUMP="${OBJDUMP_RISCV:-riscv32-esp-elf-objdump}"
else
  # nano7: the iPod nano 7G's Cortex-A8 (scripts/nano7/engine_build.bash).
  CC="${CC_ARM:-arm-none-eabi-gcc}"
  CXX="${CXX_ARM:-arm-none-eabi-g++}"
  AR="${AR_ARM:-arm-none-eabi-gcc-ar}"
  OBJDUMP="${OBJDUMP_ARM:-arm-none-eabi-objdump}"
fi
WORLD_CC="${MRBBC_WORLD_CC:-clang}"
# A nix-wrapped clang adds host hardening flags the ARM target rejects; use the compiler it wraps.
orig_cc="$(dirname "$(command -v "$WORLD_CC")")/../nix-support/orig-cc"
[ -z "${MRBBC_WORLD_CC:-}" ] && [ -f "$orig_cc" ] && WORLD_CC="$(cat "$orig_cc")/bin/clang"
CPU="-mcpu=cortex-m4 -mthumb -mfloat-abi=hard -mfpu=fpv4-sp-d16"
[ "$target" = xtensa ] && CPU="-mlongcalls"
# The ESP32-C5's ISA (ESP-IDF's rv32imac multilib, as IDF builds its own code).
# Its libc is picolibc, as ESP-IDF's (the specs its build passes): the headers the objects see and the library the firmware
# links must be the same, or the ctype table `_ctype_` is missing at link time.
[ "$target" = riscv ] && CPU="-march=rv32imac_zicsr_zifencei -mabi=ilp32 -specs=picolibc.specs"
# Its app loader rebases 32-bit words only, so no address may come from a movw/movt pair.
[ "$target" = nano7 ] && CPU="-mcpu=cortex-a8 -mthumb -mfloat-abi=soft -mword-relocations -fno-pic"
# The gcc objects take the C++ firmware's flags: LTO with the app (app/wio/lto_link.py; WIO_LTO=0 turns
# both off), so their archive goes through gcc-ar.
LTO=-flto
[ "${WIO_LTO:-1}" = 0 ] || [ "$target" != arm ] && LTO=
# WIO_F_CPU: the CPU clock in Hz (app/wio/cpu_clock.py gives the PlatformIO objects the same one).
# MRBBC_BOARD_DEFS: another Cortex-M4F board's defines in place of the Wio Terminal's (scripts/sl6806/build.bash).
BOARD_DEFS="${MRBBC_BOARD_DEFS:--DWIO_TERMINAL -DARDUINO=10812 -DARDUINO_ARCH_SAMD -DF_CPU=${WIO_F_CPU:-180000000}L -D__SAMD51P19A__ -D__SAMD51__ -D__FPU_PRESENT -DARM_MATH_CM4 -DARDUINO_WIO_TERMINAL}"
# WIO_BUILD_FLAGS' -D flags (scripts/wio/build.bash) reach the gem's sources too, as -DWIO_FRAME_STATS needs.
if [ -z "${MRBBC_BOARD_DEFS:-}" ]; then
  for flag in ${WIO_BUILD_FLAGS:-}; do
    case "$flag" in -D*) BOARD_DEFS="$BOARD_DEFS $flag" ;; esac
  done
fi
# The call-error record's buffers (mrbrt.h MrbbcCallError) are in the stack of every rescue and protect: a class name or a message
# past these is cut in the record (the exception object keeps it whole). The lowering is told their sum.
ERR_KIND=${MRBBC_ERROR_KIND_BYTES:-64} ERR_MSG=${MRBBC_ERROR_MESSAGE_BYTES:-128}
# The deepest block nesting of the world (4 gives the one it has, 2, room to grow; the lowering refuses a deeper block): every closure
# and every block record on the stack keeps that many frames.
MAX_DEPTH=${MRBBC_MAX_DEPTH:-4}
# WIO_RC=1 selects reference counting without tracing GC (precise roots).
if [ "${WIO_RC:-0}" = 1 ]; then
  GC_CONSERVATIVE=0
else
  GC_CONSERVATIVE=1
fi
COMMON_FLAGS="$CPU -Os $LTO -DMRBBC_ERROR_KIND_BYTES=$ERR_KIND -DMRBBC_ERROR_MESSAGE_BYTES=$ERR_MSG -DMRBBC_MAX_DEPTH=$MAX_DEPTH -fmerge-all-constants -ffunction-sections -fdata-sections -DMRBBC_VALUE=4 -DRPGMAKER_MRBBC=1 -DNFCX_PRESYM_EXTERN=1 -DMRBBC_GC_CONSERVATIVE=$GC_CONSERVATIVE -DMRBBC_BUILTIN_SETJMP=1 ${MRBBC_EXTRA_FLAGS:-} -DSTBI_NO_THREAD_LOCALS $BOARD_DEFS"

# 1. The Ruby compiler: nfcxx's mrbc_rb (Ruby >= 3.4 with Prism), or the one MRBC names.
mrbc="${MRBC:-$nfcxx/bc2cpp/tools/mrbc_rb/bin/mrbc_rb}"
if [ ! -x "$mrbc" ]; then
  echo "error: no mrbc at $mrbc (set MRBC=/path/to/mrbc)" >&2
  exit 1
fi

# 2. Build mrbbc_lower on host.
lower="${BC2CPP_MRBBC_LOWER:-$work/mrbbc_lower}"
src="$nfcxx/tools/mrbbc"
if [ -z "${BC2CPP_MRBBC_LOWER:-}" ] && { [ ! -x "$lower" ] || [ -n "$(find "$src" -newer "$lower" -name '*.[ch]pp' | head -n 1)" ]; }; then
  c++ -std=c++17 -O2 -Wall -Wextra -Werror -I"$src" -o "$lower" \
    "$src/mrb_rite.cpp" "$src/mrb_lower.cpp" "$src/mrbbc_lower_main.cpp"
fi

# 4. Generate cp932 and shinonome tables.
export cp932_table="${cp932_table:-$root/data/unicode-mappings/bestfit932.txt}"
export jis0208_table="${jis0208_table:-$root/data/unicode-mappings/JIS0208.TXT}"
[ -s "$work/gen_lcf/cp932.cc" ] || (cd "$work/gen_lcf" && ruby "$root/mruby-lcf/cp932_to_unicode.rb")
# The kanji face goes to the card as in the former C++ firmware: 165 KB of flash otherwise.
export SHINONOME_GOTHIC_SD_FILE="${SHINONOME_GOTHIC_SD_FILE-gothic.bin}"
GOTHIC_SD_PATH="${RGSS_SHINONOME_GOTHIC_SD_PATH-/gothic.bin}"
# The nano 7 app has no card to load the kanji face from: it stays in the image.
[ "$target" = nano7 ] && unset SHINONOME_GOTHIC_SD_FILE && SHINONOME_GOTHIC_SD_FILE= GOTHIC_SD_PATH=
[ -s "$work/gen_rgss/shinonome.cxx" ] && { [ -z "$SHINONOME_GOTHIC_SD_FILE" ] || [ -s "$work/gen_rgss/$SHINONOME_GOTHIC_SD_FILE" ]; } || (cd "$work/gen_rgss" && ruby "$root/mruby-rgss/gen_shinonome_data.rb")

# ROM_SCHEMA: LCF::Schema as constant tables in flash, as in the C++ firmware (mruby-lcf/mrbgem.rake), not Hashes on
# the heap. The world compiles the checked-in handles (mrblib_rom/schema.rb), so they must be what schema.rb gives today.
schema_gen=("$root/mruby-lcf/gen_schema_rom.rb" "$root/mruby-lcf/mrblib/schema.rb" "$root/mruby-lcf/mrblib/lcf.rb")
ruby "${schema_gen[@]}" --rb "$work/gen_lcf/schema_handles.rb"
cmp -s "$work/gen_lcf/schema_handles.rb" "$root/mruby-lcf/mrblib_rom/schema.rb" || {
  echo "error: mruby-lcf/mrblib_rom/schema.rb is stale (see gen_schema_rom.rb)" >&2
  exit 1
}
ruby "${schema_gen[@]}" --cc "$work/gen_lcf/schema_rom.cc"

# 5. Lower & C-emit the Wio Ruby world (--value=4 --pointer=4 --no-ic).
enum_rb="$work/enum.rb"
ruby -e '
  src = File.read(ARGV[0])
  src.sub!(/\n  def hash\n.*?\n  end\n/m, "\n")
  # No Wio caller uses inject/reduce(:sym); dropping the sole __send__ removes mrbbc_find_dyn and mrbbc_static_names.
  unless src.sub!("result.__send__(sym, val)", "raise(NotImplementedError, \"inject(sym) not in Wio world\")")
    abort("enum.rb: inject __send__ not found")
  end
  File.write(ARGV[1], src)
' "$root/scripts/mrbbc/mrblib/enum.rb" "$enum_rb"

# A guarded direct call costs flash at every site: the Wio takes them only in the functions its traces find hot.
guard_list= size_flags=
[ "$target" = arm ] && [ -z "${MRBBC_BOARD_DEFS:-}" ] && guard_list="$root/app/wio/mrbbc_hot.txt"
# Nor the accessors' slot hints, which keep equal accessors from merging.
# Integer arithmetic is inlined in those same functions only. --no-private-names: a NoMethodError for a private or protected
# method shows `<sym>` for its name.
[ -n "$guard_list" ] && size_flags="--no-accessor-slot-hints --int-inline-in=$guard_list --literal-respond-to --no-private-names"

NFCXX="$nfcxx" ruby -e '
  root, enum_rb, mrbc, lower, work, err_bytes, max_depth, guard_list, size_flags = ARGV
  require "#{root}/tools/rpg2k_debug_tools_config"
  rpg2k_excl = Rpg2kDebugToolsConfig::DROPPED_RBS.map { |f| "#{root}/#{f}" }
  # The VM shim masks the builtin WeakRef#__getobj__ during lowering.
  rpg2k_excl << "#{root}/mruby-rpg2k/mrblib/weakref.rb"
  # maniac_off.rb, below, has its stand-ins.
  rpg2k_excl << "#{root}/mruby-rpg2k/mrblib/scene/battle_maniac.rb"
  rpg2k_excl << "#{root}/mruby-rpg2k/mrblib/game/maniac_regexp.rb"
  rpg2k_files = Dir.glob("#{root}/mruby-rpg2k/mrblib/**/*.rb").sort - rpg2k_excl
  rpg2k_files << "#{root}/#{Rpg2kDebugToolsConfig::OFF_RB}"
  rpg2k_files.map! { |f| File.basename(f) == "map_tts.rb" ? "#{root}/mruby-rpg2k/mrblib_limited/map_tts_off.rb" : f }
  rpg2k_files.map! { |f| f.end_with?("/game/maniac.rb") ? "#{root}/mruby-rpg2k/mrblib_limited/maniac_off.rb" : f }
  rpg2k_files.reject! { |f| f.end_with?("/scene/map_maniac.rb") }
  Rpg2kDebugToolsConfig.verify_world!(rpg2k_files)
  files = [enum_rb] + (Dir.glob("#{root}/mruby-lcf/mrblib/*.rb") +
    Dir.glob("#{root}/mruby-rgss/mrblib/*.rb") +
    rpg2k_files).sort
  files.map! { |f| f == "#{root}/mruby-lcf/mrblib/schema.rb" ? "#{root}/mruby-lcf/mrblib_rom/schema.rb" : f }
  # the wio-only mrblib rewrites (scripts/wio/world_strip.rb; WIO_WORLD_STRIP picks the passes)
  require "#{root}/scripts/wio/world_strip"
  files = WioWorldStrip.world(files, "#{work}/world_strip", WioWorldStrip.passes)
  # Exclude non-Wio gem backends (iterm, m5stack, psp, sixel, tts) so their methods/owners do not block static dispatch.
  non_wio = /\A(?:iterm|m5stack|psp|sixel|tts\.cxx)/
  src_files = Dir.glob("#{root}/{mruby-lcf,mruby-rgss,mruby-rpg2k}/src/**/*.{c,cpp,cxx,h,hxx}")
    .reject { |f| non_wio.match?(File.basename(f)) }
  src = src_files.map { |f| File.read(f) }.join("\n")
  natives = src.scan(/mrb_define_(?:method|class_method|module_function|singleton_method)\s*\([^,]+,\s*[^,]+,\s*"([^"]+)"/).flatten
  natives += src.scan(/mrb_define_alias\s*\([^,]+,\s*[^,]+,\s*"([^"]+)"/).flatten
  natives += src.scan(/MRB_MT_ENTRY\([^,]+,\s*MRB_SYM\(([^)]+)\)/).flatten
  natives += src.scan(/MRB_MT_ENTRY\([^,]+,\s*MRB_SYM_Q\(([^)]+)\)/).flatten.map { |s| "#{s}?" }
  natives += src.scan(/MRB_MT_ENTRY\([^,]+,\s*MRB_SYM_B\(([^)]+)\)/).flatten.map { |s| "#{s}!" }
  natives += src.scan(/MRB_MT_ENTRY\([^,]+,\s*MRB_SYM_E\(([^)]+)\)/).flatten.map { |s| "#{s}=" }
  natives += %w[initialize string read write puts print printf pos pos= rewind seek eof? size length string= close closed? readchar getc readbyte getbyte each_byte lines each_line ungetc <<]
  natives.uniq!
  # mruby-rgss/src/lib.cxx only wraps Class.new under #ifdef MRB_VM_FREE (not Wio); keeping "new" here disables g_new_safe.
  natives.delete("new")
  owners = src.scan(/mrb_define_(?:class|module)(?:_under)?\s*\([^)]*?"([A-Z][A-Za-z0-9_]*)"/).flatten
  owners += src.scan(/mrb_(?:class|module)_get(?:_under)?\s*\([^)]*?"([A-Z][A-Za-z0-9_]*)"/).flatten
  owners += src.scan(/mrb_const_get\s*\([^)]*?"([A-Z][A-Za-z0-9_]*)"/).flatten
  owners += %w[File IO StringIO]
  File.write("#{work}/native_owners.txt", owners.uniq.sort.join("\n") + "\n")
  native_owners_flag = ENV["WIO_NATIVE_OWNERS"] == "0" ? [] : ["--native-owners=#{work}/native_owners.txt"]
  native_names_flag =
    if ENV["WIO_TYPE_FLOW"] == "0"
      []
    else
      # Match scripts/mrbbc/desktop.rb: every symbol/string/ivar name C sources spell may be called or stored by a native.
      nn_src = src + Dir.glob("#{root}/app/wio/src/*.{c,cpp,cxx,h,hxx}")
        .reject { |f| File.basename(f).match?(/\A(?:maix_|sd_upload|audio_test|qspi_flash)/) }
        .map { |f| File.read(f) }.join("\n")
      nn = nn_src.scan(/"(@?[A-Za-z_][A-Za-z0-9_]*[?!=]?)"/).flatten
      { "" => "", "_Q" => "?", "_B" => "!", "_E" => "=" }.each do |suffix, mark|
        nn += nn_src.scan(/MRB_SYM#{suffix}\(\s*(\w+)\s*\)/).flatten.map { |n| "#{n}#{mark}" }
      end
      nn += nn_src.scan(/MRB_IVSYM\(\s*(\w+)\s*\)/).flatten.map { |n| "@#{n}" }
      File.write("#{work}/native_names.txt", nn.uniq.sort.join("\n") + "\n")
      ["--native-names=#{work}/native_names.txt"] + %w[RPG2k RPG2k3 Game LCF].map { |m| "--type-flow-in=#{m}" }
    end
  # --prune-uncalled: only C-to-Ruby symbol/method/const/ivar references from Wio sources and mruby_compat;
  # mrbbc_lower already preserves runtime hooks (implicit_call_names), so scanning mrbrt.c/non-Wio apps is unnecessary.
  rt = File.join(ENV.fetch("NFCXX"), "tests/mrbbc/runtime")
  wio_app_files = Dir.glob("#{root}/app/wio/src/*.{c,cpp,cxx,h,hxx}")
    .reject { |f| File.basename(f).match?(/\A(?:maix_|sd_upload|audio_test|qspi_flash)/) }
  csrc = src + wio_app_files.map { |f| File.read(f) }.join("\n") +
    Dir.glob(["#{rt}/mruby_compat/**/*", "#{root}/scripts/mrbbc/include/*.h"]).select { |f| File.file?(f) }.map { |f| File.read(f) }.join("\n")
  keep = csrc.scan(/MRB_[IOS]?SYM\((\w+)\)/).flatten
  keep += csrc.scan(/MRB_IVSYM\((\w+)\)/).flatten.map { |s| "@#{s}" }
  keep += csrc.scan(/MRB_[IOS]?SYM_Q\((\w+)\)/).flatten.map { |s| "#{s}?" }
  keep += csrc.scan(/MRB_[IOS]?SYM_B\((\w+)\)/).flatten.map { |s| "#{s}!" }
  keep += csrc.scan(/MRB_[IOS]?SYM_E\((\w+)\)/).flatten.map { |s| "#{s}=" }
  keep += csrc.scan(/HARNESS_SYM\((\w+)\)/).flatten
  keep += csrc.scan(/mrb_(?:funcall\w*|intern\w*|const_\w+|class_get\w*|module_get\w*|iv_\w+|attr_get|respond_to|define_method|define_class_method|define_module_function|define_singleton_method|define_alias)\s*\([^;]*?"([A-Za-z_@][A-Za-z0-9_]*[?!=]?)"/).flatten
  File.write("#{work}/keep_names.txt", keep.uniq.sort.join("\n") + "\n")
  system(mrbc, "-o", "#{work}/world.mrb", *files) || abort("mrbc failed")
  # EventCommand#parameters is the only parameters reader. Proc reflection would retain every method signature.
  # mruby-time is not in the wio build: Time is a NameError, which the engine rescues.
  # WIO_MRBBC_PRUNE=0 keeps every method body (a measurement baseline)
  # --closed-consts: the world is closed and its constants do not change after their definitions run, so a read is an inlined
  # immediate or a global its definition writes, with no lookup; WIO_CLOSED_CONSTS=0 reads them all through the constant cache
  static_const = ENV["WIO_CLOSED_CONSTS"] == "0" ? [] : ["--closed-consts", "--closed-native=#{root}/scripts/wio/closed_native.txt", "--closed-host=#{root}/scripts/wio/closed_host.txt"]
  # --no-sym-names: names are indexed into mrbbc_symtab; only symbols that need C strings keep one (and --def-rows3 stays active)
  prune = ENV["WIO_MRBBC_PRUNE"] == "0" ? [] : ["--prune-uncalled", "--keep-names=#{work}/keep_names.txt"]
  entries = %w[initialize/1 main_loop/0 current_scene_name/0].map { |name| "--entry-point=RPG2k##{name}" }
  rc_flags = ENV["WIO_RC"] == "1" ? ["--rc-heap-counts"] : []
  modfn_h = File.read("#{root}/scripts/mrbbc/include/nfcx_modfn_shims.h")
  modfn = modfn_h.scan(/^int nfcx_modfn_(lcf_(\w+))\(MV\* ret,\s+([^)]*)\);/)
                 .map { |symbol, method, params| "LCF #{method} #{symbol} #{params.split(",").size}" }
  raise "nfcx_modfn_shims.h has a declaration not of the form read here" unless modfn.size == modfn_h.scan(/^int /).size
  File.write("#{work}/module_natives.txt", modfn.join("\n") + "\n")
  args = entries + ["--value=4", "--pointer=4", "--no-ic", "--call-error-bytes=#{err_bytes}", "--max-depth=#{max_depth}", "--no-ver-loops", "--no-ver-regions", "--no-enter-inline", "--no-rt-direct", "--shared-dispatch", "--flat-dispatch", "--no-flt-inline", "--no-mul-inline", "--no-live-roots", "--no-sym-names", "--def-rows3", "--sym-map=#{work}/sym_map.txt", "--ivar-slot-hints", "--without-gem=mruby-time", "--without-gem=mruby-proc-ext", "--static-mixins", "--module-natives=#{work}/module_natives.txt", "--untyped-natives=#{root}/scripts/wio/untyped_natives.txt"] + static_const + rc_flags + size_flags.to_s.split + ENV.fetch("MRBBC_LOWER_EXTRA", "").split + prune + native_owners_flag + native_names_flag + natives.map { |n| "--native-method=#{n}" } + ["#{work}/world.mrb"]
  ir = IO.popen([lower, *args], &:read)
  abort("mrbbc_lower failed") unless $?.success?
  File.write("#{work}/world.ir", ir)
' "$root" "$enum_rb" "$mrbc" "$lower" "$work" "$((ERR_KIND + ERR_MSG))" "$MAX_DEPTH" "$guard_list" "$size_flags"

# --presym: the world defines the presym table over its own symbol names (NFCX_PRESYM_EXTERN).
ruby "$nfcxx/scripts/pathb-c-emit.rb" --presym="$presym/nfcx_presym.h" --pack-call-names "$work/world.ir" > "$work/world.c"

# 5b. The runtime this world needs: no gem parts (mruby-time is out above; mruby-complex, -random and -enum-lazy are not in
# the C++ firmware either, and their stand-ins raise NotImplementedError), newlib's libm instead of CORE-MATH's correctly
# rounded one, only the builtin codes the world passes (mrbbc-used-builtins.rb), and Naraku only when the world names
# Regexp, URI or grapheme_clusters, whose UTF-8 path needs it (otherwise a String pattern matches as a literal and those
# raise NotImplementedError).
RT_FLAGS=(
  # mruby's strings and ENV, as the VM build's (scripts/mrbbc/desktop.rb)
  -DMRBBC_ENC_MRUBY=1 -DMRBBC_ENV_WRITABLE=1
  -DMRBBC_HOST_IO=1
  # the lowering's --def-rows3: the world is one module
  -DMRBBC_DEF_ROWS3=1
  -DMRBBC_SEPARATE_GEMS=1 -DMRBBC_CRMATH=0 -DMRBBC_LOOKUP_CACHE=${WIO_LOOKUP_CACHE:-64}
  # names below RAM are flash strings, so the method cache keeps every answer for them, a miss too (a send of a native
  # method to a class)
  -DMRBBC_ROM_NAMES_BELOW=0x20000000u
  # no send IC, ivar cache or SEND_CACHE here: a collection keeps the lookup caches; 4 constants for the reads that stay lookups
  # (the native constants and the A::B of a receiver --closed-consts cannot prove)
  -DMRBBC_STABLE_LOOKUP=1 -DMRBBC_CONST_CACHE=${WIO_CONST_CACHE:-4}
  -DMRBBC_NO_SYM_CACHE=1 -DMRBBC_NO_GVAR_CACHE=1 -DMRBBC_NO_IVAR_CACHE=1 -DMRBBC_POOL_CHUNK=1024 -DMRBBC_POOL_SMALL=256 -DMRBBC_POOL_GRAN=8 -DMRBBC_NO_ESC_POOL=1 -DMRBBC_NARROW_HDR=1
  -include "$work/mrbbc_used.h"
)
[ -n "${MRBBC_RT_EXTRA:-}" ] && read -r -a _rt_extra <<< "$MRBBC_RT_EXTRA" && RT_FLAGS+=("${_rt_extra[@]}")
if [ "${WIO_CORE_ARITY:-0}" != 1 ]; then
  # Skip the core arity table (mrbbc_core_arity.inc); bad builtin arity raises NotImplementedError instead of ArgumentError.
  RT_FLAGS+=(-DMRBBC_NO_CORE_ARITY=1)
fi
if [ "${WIO_RC:-0}" = 1 ]; then
  RT_FLAGS+=(-DMRBBC_RC=1 -DMRBBC_RC_DEFERRED=1 -DMRBBC_RC_CYCLES=1)
else
  # Collect before transient title objects fill the pool and crowd out native graphics allocations.
  RT_FLAGS+=(-DMRBBC_GC_MIN_THRESHOLD=4096 -DMRBBC_GC_GROWTH_PERCENT=6)
fi
# --literal-respond-to: the world makes no Symbol at run time, so the core method lists are cut to its own names; respond_to? of a
# core value by any other name raises NotImplementedError.
ruby "$nfcxx/scripts/mrbbc-used-builtins.rb" --literal-respond-to "$work/world.ir" "$rt" > "$work/mrbbc_used.h"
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

# 6. Write mrbbc_wio_init.c (bridges wio_game.cxx's rpg_maker_init_* entry points).
cat > "$work/mrbbc_wio_init.c" << 'EOF'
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

# 7. Compile runtime, world, and gem C/C++ objects.
INC=(-I"$compat" -I"$rt" -I"$presym" -I"$root/include" -I"$root/scripts/mrbbc/include" -I"$unialgo_dir/include" -I"$stb_dir" -I"$work/gen_lcf" -I"$work/gen_rgss" -I"$root/mruby-lcf/src" -I"$root/mruby-rgss/src" -I"$root/mruby-rpg2k/src" -I"$root/app/wio")
INC+=(-DLCF_ROM_SCHEMA)
# The world's :double codec and the ROM schema's defaults must agree (schema_rom.hxx).
nofloat="$(ruby -e 'require ARGV[0]; print WioWorldStrip.passes.include?("nofloat")' "$root/scripts/wio/world_strip")"
[ "$nofloat" = true ] && INC+=(-DLCF_FIXED_DOUBLE)
[ -n "$SHINONOME_GOTHIC_SD_FILE" ] && [ -n "$GOTHIC_SD_PATH" ] && INC+=("-DRGSS_SHINONOME_GOTHIC_SD_PATH=\"$GOTHIC_SD_PATH\"")
if [ -n "$arduino_inc" ]; then
  IFS=':' read -ra extra <<< "$arduino_inc"
  for d in "${extra[@]}"; do
    [ -n "$d" ] && INC+=("-I$d")
  done
fi

$CC $COMMON_FLAGS -std=c99 "${RT_FLAGS[@]}" -c "$rt/mrbrt.c" -o "$work/mrbrt.o"
$CC $COMMON_FLAGS -std=c99 -I"$rt" -c "$root/app/wio/mrbbc/files.c" -o "$work/files.o"
$CC $COMMON_FLAGS -std=c99 -I"$rt" -c "$rt/mrbrt_host_default.c" -o "$work/host_default.o"
$CXX $COMMON_FLAGS -std=gnu++17 -I"$compat" -I"$presym" -c "$compat/mruby_c.cpp" -o "$work/mruby_c.o"
$CC $COMMON_FLAGS -std=c99 -I"$compat" -I"$presym" -c "$work/mrbbc_wio_init.c" -o "$work/mrbbc_wio_init.o"
if [ "$target" = xtensa ] || [ "$target" = riscv ]; then
  $CC $COMMON_FLAGS -std=c99 -I"$rt" -I"$root/scripts/mrbbc/include" -c "$work/world.c" -o "$work/world.o"
  : > "$wio_out/qspi_xip_hot_mrbbc.txt"
elif [ "$target" = nano7 ]; then
  $CC $COMMON_FLAGS -std=c99 -I"$rt" -I"$root/scripts/mrbbc/include" -c "$work/world.c" -o "$work/world.o"
else
# Clang's IR and machine outliners share the repeated call sequences in the Ruby world.
# No -machine-outliner-reruns: clang 21 then outlines calls out of helpers that leave by a tail call, and those lose lr.
# -nostdinc keeps the host's headers out; clang's own and newlib's are the target's.
newlib_inc="$(dirname "$($CC -print-libgcc-file-name)")/../../../../arm-none-eabi/include"
[ -d "$newlib_inc" ] || newlib_inc=/usr/include/newlib
"$WORLD_CC" --target=thumbv7em-none-eabihf $CPU -Oz -ffunction-sections -fdata-sections -nostdinc \
  -isystem "$("$WORLD_CC" -print-resource-dir)/include" -isystem "$newlib_inc" \
  -Xclang -fmerge-functions -mllvm -ir-outliner \
  -DMRBBC_VALUE=4 -I"$rt" -I"$root/scripts/mrbbc/include" -c "$work/world.c" -o "$work/world.o"
# WIO_QSPI_HOT=0: no hot list (scripts/wio/qspi_xip_hot.rb chooses one from a build without).
hot_list="$root/app/wio/mrbbc_hot.txt"
[ "${WIO_QSPI_HOT:-1}" = 0 ] && hot_list=/dev/null
placed="$(MRBBC_SYM_MAP="$work/sym_map.txt" ruby "$root/scripts/wio/mrbbc_names.rb" place "$work/world.ir" "$hot_list" \
  "$wio_out/qspi_xip_hot_mrbbc.txt" "$work/world.o" "$OBJDUMP")"
echo "$placed"
# A list whose names the world no longer has pins nothing (qspi_xip_hot.rb chooses it again).
read -r found wanted < <(sed -En 's/.*: ([0-9]+) of ([0-9]+) names.*/\1 \2/p' <<<"$placed")
[ $((found * 4)) -ge $((wanted * 3)) ] || { echo "error: app/wio/mrbbc_hot.txt: only $found of $wanted names are in this world" >&2; exit 1; }
fi

CXX_SRCS=(
  "$root/mruby-lcf/src/lcf.cxx"
  "$root/scripts/mrbbc/lcf_modfn.cxx"
  "$work/gen_lcf/cp932.cc"
  "$work/gen_lcf/schema_rom.cc"
  "$root/mruby-rpg2k/src/rgss_ext.cxx"
  "$root/mruby-rgss/src/lib.cxx"
  "$root/mruby-rgss/src/audio.cxx"
  "$root/mruby-rgss/src/terminal.cxx"
  "$root/mruby-rgss/src/gfx_own.cxx"
  "$root/mruby-rgss/src/default_font.cxx"
  "$root/mruby-rgss/src/log_bridge.cxx"
  "$root/mruby-rgss/src/profiler.cxx"
  "$root/mruby-rgss/src/input_bridge.cxx"
  "$root/mruby-rgss/src/tts_off.cxx"
  "$work/gen_rgss/shinonome.cxx"
  "$root/mruby-rgss/src/window_title.cxx"
)
if [ -n "$arduino_inc" ]; then
  CXX_SRCS+=(
    "$root/mruby-rgss/src/wio.cxx"
    "$root/mruby-rgss/src/wio_audio.cxx"
    "$root/mruby-rgss/src/wio_input_bridge.cxx"
  )
fi

# Portable over include/wio.hxx: the nano 7 has no Arduino core but needs the bridge.
[ "$target" = nano7 ] && CXX_SRCS+=("$root/mruby-rgss/src/wio_input_bridge.cxx")

OBJS=("$work/mrbrt.o" "$work/files.o" "$work/host_default.o" "$work/mruby_c.o" "$work/mrbbc_wio_init.o" "$work/world.o")
for f in "${CXX_SRCS[@]}"; do
  obj="$work/$(basename "${f%.*}").o"
  $CXX $COMMON_FLAGS -std=gnu++17 -fno-rtti -fno-threadsafe-statics "${INC[@]}" -c "$f" -o "$obj"
  OBJS+=("$obj")
done

for o in "$work"/rx_objs/*.o; do
  [ -e "$o" ] && OBJS+=("$o")
done

rm -f "$wio_out/lib/libmruby.a"
"$AR" rcs "$wio_out/lib/libmruby.a" "${OBJS[@]}"

# 8. Populate include/ with mruby_compat headers + mrbrt.h (needed by mruby_types.h).
cp -r "$compat"/* "$wio_out/include/"
# An nfcxx that still ships its own table keeps it beside mruby.h, where it wins over -I"$presym" above; stage the same one.
[ -e "$compat/nfcx_presym.h" ] || { echo '#define NFCX_PRESYM_EXTERN 1'; cat "$presym/nfcx_presym.h"; } > "$wio_out/include/nfcx_presym.h"
# The firmware's own sources include these headers without the -D flags above: the staged mrbrt.h pins the value layout and
# the collector mode (and the call-error record's size) the library was built with, or the two halves disagree on MV's size.
{
  printf '#ifndef MRBBC_VALUE\n#define MRBBC_VALUE 4\n#endif\n#ifndef MRBBC_GC_CONSERVATIVE\n#define MRBBC_GC_CONSERVATIVE %d\n#endif\n' "$GC_CONSERVATIVE"
  [ "${WIO_RC:-0}" = 1 ] && printf '#ifndef MRBBC_RC\n#define MRBBC_RC 1\n#endif\n#ifndef MRBBC_RC_DEFERRED\n#define MRBBC_RC_DEFERRED 1\n#endif\n#ifndef MRBBC_RC_CYCLES\n#define MRBBC_RC_CYCLES 1\n#endif\n'
  printf '#ifndef MRBBC_ERROR_KIND_BYTES\n#define MRBBC_ERROR_KIND_BYTES %d\n#endif\n#ifndef MRBBC_ERROR_MESSAGE_BYTES\n#define MRBBC_ERROR_MESSAGE_BYTES %d\n#endif\n' "$ERR_KIND" "$ERR_MSG"
  cat "$rt/mrbrt.h"
} > "$wio_out/include/mrbrt.h"
# Adjust relative includes ("../mrbrt.h" -> "mrbrt.h") in the staged copy.
sed -i 's|#include "../mrbrt.h"|#include "mrbrt.h"|' "$wio_out/include"/*.h
echo "mrbbc wio libmruby.a built: $wio_out/lib/libmruby.a"
