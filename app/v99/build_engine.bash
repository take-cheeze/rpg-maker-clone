#!/usr/bin/env bash
# Builds /v99/engine.bin: app/v99/build_engine.bash [BUILD_DIR]. Needs a csky-elf toolchain (CSKY_PREFIX) and Ruby >= 3.4
# for nfcxx's mrbc_rb (nix develop .#mrbbc). The engine is the Wio's mrbbc world (scripts/wio/mrbbc_mruby.bash) compiled
# for CK803, without the debug pass of world_strip.rb, so recovered errors still reach the log.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
out="${1:-$root/build-v99/engine}"
tool="${CSKY_PREFIX:-csky-elf-}"
app="$root/app/v99"
mkdir -p "$out"
out="$(cd "$out" && pwd)"

# The Wio script with the CPU swapped, clang's Thumb build of the world replaced by the target gcc's, and this board's
# sources added. Each replacement must match, so a change there stops the build here.
python3 -I - "$root/scripts/wio/mrbbc_mruby.bash" "$out/mrbbc_v99.bash" "$root" <<'PY'
import re, sys
source, dest, root = sys.argv[1:]
s = open(source).read()

def sub(pattern, repl, count=1):
    global s
    s, n = re.subn(pattern, lambda m: repl, s, count=count, flags=re.M | re.S)
    if n != count:
        sys.exit(f"{source}: {pattern!r} matched {n} times")

sub(r'^root="\$\(cd .*?$', f'root="{root}"')
# The code merger of nfcxx's QBE fork cuts about a fifth of the world's code and a tenth of the runtime's: those two are
# compiled to assembly, their repeated instruction runs merged, and then assembled.
sub(r'^CPU="[^"]*"$', r'''CPU="-mcpu=ck803"
v99_cc() { # COMPILER ARGS...
  local cc="$1" obj="" prev="" a args=()
  shift
  for a; do
    [ "$prev" = -o ] && obj="$a"
    prev="$a"
  done
  case "$obj" in */world.o | */mrbrt.o) ;; *) "$cc" "$@"; return ;; esac
  local outline="${CSKY_OUTLINE:-$nfcxx/3rd/qbe/tools/csky-outline.py}"
  if [ ! -f "$outline" ]; then
    echo "v99: no code merger at $outline; building a larger engine (set CSKY_OUTLINE)" >&2
    "$cc" "$@"
    return
  fi
  for a; do
    case "$a" in -c) args+=(-S) ;; "$obj") args+=("${obj%.o}.s") ;; *) args+=("$a") ;; esac
  done
  "$cc" "${args[@]}"
  python3 -I "$outline" --as "${cc%gcc}as -mcpu=ck803" "${obj%.o}.s" "${obj%.o}.merged.s"
  "$cc" $CPU -c "${obj%.o}.merged.s" -o "$obj"
}
CC="v99_cc $CC"''')
sub(r'^if \[ "\$target" = xtensa \]; then\n  \$CC \$COMMON_FLAGS -std=c99 -I"\$rt" -c "\$work/world\.c".*?^fi\n(?=\nCXX_SRCS=\()',
    'python3 -I "$root/app/v99/v99_engine_align.py" "$work/world.c"\n'
    '$CC $COMMON_FLAGS -std=c99 -I"$rt" -c "$work/world.c" -o "$work/world.o"\n')
# more heap than the Wio: collect less often
sub(r'-DMRBBC_GC_MIN_THRESHOLD=4096 -DMRBBC_GC_GROWTH_PERCENT=6',
    '-DMRBBC_GC_MIN_THRESHOLD=65536 -DMRBBC_GC_GROWTH_PERCENT=25')
sub(r'^OBJS=\("\$work/mrbrt\.o"', 'CXX_SRCS+=("$root/mruby-rgss/src/wio_input_bridge.cxx")\nfor f in v99_hal v99_lcd '
    'v99_files v99_audio v99_rgss_audio; do CXX_SRCS+=("$root/app/v99/src/$f.cxx"); done\nCXX_SRCS+=("$root/app/v99/v99_engine_main.cxx")\n'
    'INC+=(-I"$root/app/v99/src")\nOBJS=("$work/mrbrt.o"')
open(dest, "w").write(s)
PY

# Measured for size on this CPU (about 64 KB): no scheduling after register allocation, which keeps repeated
# sequences alike for the merger, and fewer register saves around calls.
size_flags="-fno-schedule-insns2 -fno-caller-saves -fno-cse-follow-jumps"

MRBBC_EXTRA_FLAGS="$size_flags ${MRBBC_EXTRA_FLAGS:-}" \
CC_ARM="${tool}gcc" CXX_ARM="${tool}g++" AR_ARM="${tool}gcc-ar" OBJDUMP_ARM="${tool}objdump" WIO_LTO=0 \
  MRBBC_BOARD_DEFS="-DWIO_TERMINAL -DF_CPU=240000000L" WIO_WORLD_STRIP="${WIO_WORLD_STRIP:-nofloat,inline,profiler}" \
  RGSS_SHINONOME_GOTHIC_SD_PATH="${RGSS_SHINONOME_GOTHIC_SD_PATH-/v99/gothic.bin}" \
  bash "$out/mrbbc_v99.bash" "$out"

flags=(-mcpu=ck803 -Os -ffunction-sections -fdata-sections)
"${tool}g++" "${flags[@]}" -std=gnu++17 -I"$root/3rd/uni-algo/include" -c "$root/3rd/uni-algo/src/data.cpp" \
  -o "$out/unialgo.o"
"${tool}gcc" "${flags[@]}" -c "$app/v99_engine_start.S" -o "$out/start.o"
# newlib links a second formatter for the integer-only printfs (assert uses one); the full one serves both
"${tool}g++" "${flags[@]}" -nostartfiles -T "$app/v99_engine.ld" -Wl,--gc-sections \
  -Wl,--defsym=_vfiprintf_r=_vfprintf_r -Wl,--defsym=_svfiprintf_r=_svfprintf_r \
  -Wl,--wrap=write -Wl,--wrap=open -Wl,--wrap=read -Wl,--wrap=_Z15v99_lcd_presentv -Wl,--wrap=malloc -Wl,--wrap=free -Wl,--wrap=realloc -Wl,--wrap=calloc -Wl,--wrap=_Z10v99_millisv -Wl,--wrap=_Z9v99_delaym -Wl,-Map="$out/engine.map" \
  "$out/start.o" -Wl,--start-group "$out/wio/lib/libmruby.a" "$out/unialgo.o" -Wl,--end-group -u v99_engine_main \
  -lm -o "$out/engine.elf"
"${tool}objcopy" -O binary "$out/engine.elf" "$out/engine.bin"
"${tool}size" "$out/engine.elf"
echo "built $out/engine.bin ($(stat -c %s "$out/engine.bin") bytes); copy it to /v99/engine.bin on the card"
