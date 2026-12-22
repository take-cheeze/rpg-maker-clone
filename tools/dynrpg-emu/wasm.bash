#!/usr/bin/env bash
# Builds dynrpg-emu as WebAssembly and checks under Node that it answers like the
# native build. Run test.bash first, on the same directory.
# Usage: tools/dynrpg-emu/wasm.bash <build-dir>
set -euo pipefail

src=$(cd "$(dirname "$0")" && pwd)
out=$(cd "$1" && pwd)
core=$src/../../3rd/tiny386
defines=(-DI386_ENABLE_FPU -DI386_ENABLE_MMX -DI386_ENABLE_SSE -DI386_ENABLE_SSE2)
mkdir -p "$out/wasm"

# OPT2 is off for wasm in the core, which then dumps the CPU on every trap.
defines+=(-DI386_OPT2)
emcc -O2 -w "${defines[@]}" -c -o "$out/wasm/fpu.o" "$core/fpu.c"
emcc -O2 -w "${defines[@]}" -I"$core" -c -o "$out/wasm/core.o" "$src/core.c"
# No translated blocks: wasm runs everything on the interpreter.
emcc -O2 -c -o "$out/wasm/aot.o" "$src/aot_none.c"

shim=()
# Ubuntu's 3.1.6 paired with its newer clang links a main(argc, argv) out.
if [ "$(emcc -dumpversion)" = 3.1.6 ]; then
  cat > "$out/wasm/main.cpp" <<'CPP'
int real_main(int, char**) __asm__("__main_argc_argv");
extern "C" __attribute__((export_name("main"))) int entry(int, char**) __asm__("main");
int entry(int argc, char** argv) { return real_main(argc, argv); }
CPP
  shim=("$out/wasm/main.cpp")
fi

em++ -std=c++17 -O2 -fexceptions -I"$core" -o "$out/wasm/dynrpg-emu.js" \
  "$src/host.cpp" "$src/machine.cpp" "$src/runtime.cpp" "${shim[@]}" \
  "$out/wasm/core.o" "$out/wasm/fpu.o" "$out/wasm/aot.o" \
  -sNODERAWFS=1 -sINITIAL_MEMORY=402653184 -sEXIT_RUNTIME=1

requests=$(printf '%s\n' R 'D 1 Alex' 'D 2 Brian' 'A 2 Zed' 'K 2 3' 'P 2' 'C 0 @len 5, n1' \
  'C 0 @lines two%0Athree%0Afour' 'C 0 @hero 2' 'C 0 @root 2' . N . 'W 3' . 'O 3' . 'O 4' .)
cd "$out"
# Old Emscripten output trips over Node's fetch.
diff <(./dynrpg-emu --serve fixture.dll <<<"$requests") \
  <(node --no-experimental-fetch wasm/dynrpg-emu.js --serve fixture.dll <<<"$requests")
echo 'dynrpg-emu wasm test: PASS'
