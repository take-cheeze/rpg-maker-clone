#!/usr/bin/env bash
# Builds the browser's DLL host, dll-host.js and dll-host.wasm (docs/dynrpg.md, docs/rgss-dll.md). Needs emcc, ruby and 3rd/tiny386.
# Given plugin DLLs, their code is translated and built in, as in build.bash.
# Usage: tools/dynrpg-emu/page.bash <out-dir> [plugin.dll...]
set -euo pipefail

src=$(cd "$(dirname "$0")" && pwd)
core=$src/../../3rd/tiny386
mkdir -p "$1"
out=$(cd "$1" && pwd)
shift
work=$out/dll-host-work
mkdir -p "$work"
ruby "$src/../dynrpg-host/font.rb" "$work/font.hpp"

# OPT2 is off for wasm in the core, which then dumps the CPU on every trap.
core_flags=(-O2 -w -DI386_ENABLE_FPU -DI386_ENABLE_MMX -DI386_ENABLE_SSE -DI386_ENABLE_SSE2 -DI386_OPT2 "-I$core")
flags=(-std=c++17 -O2 -fexceptions -DPLUGIN_HOST_PAGE "-I$core" "-I$work")
jobs=()
compile() { "$@" & jobs+=($!); }
compile emcc "${core_flags[@]}" -c -o "$work/fpu.o" "$src/x87.c"
compile emcc "${core_flags[@]}" -c -o "$work/core.o" "$src/core.c"
tables=("$src/aot_none.c")
if [ $# -gt 0 ]; then
  generated=$(mktemp -d "$work/aot.XXXXXX")
  ruby "$src/translate.rb" "$generated" "$@"
  tables=("$generated"/*.c)
fi
compile em++ "${flags[@]}" -Dmain=dynrpg_emu_main -c -o "$work/dynrpg.o" "$src/host.cpp"
compile em++ "${flags[@]}" -Dmain=rgss_emu_main -c -o "$work/rgss.o" "$src/../rgss-dll-host/emu.cpp"
for part in machine runtime runtime_more runtime_win32 page; do
  compile em++ "${flags[@]}" -c -o "$work/$part.o" "$src/$part.cpp"
done
for job in "${jobs[@]}"; do wait "$job"; done
printf '%s\n' "${tables[@]}" |
  xargs -P "$(nproc)" -I{} sh -c 'emcc -O2 "-I$2" -c -o "$3/$(basename "$1" .c).o" "$1"' sh {} "$src" "$work"
objects=()
for table in "${tables[@]}"; do objects+=("$work/$(basename "$table" .c).o"); done

# The CPU core never runs a trap itself, so nothing waits under it: leaving it out of Asyncify keeps it fast.
em++ -O2 -fexceptions -o "$out/dll-host.js" "$work"/{fpu,core,dynrpg,rgss,machine,runtime,runtime_more,runtime_win32,page}.o "${objects[@]}" \
  "--post-js=$src/page_post.js" -lproxyfs.js -sMODULARIZE=1 -sEXPORT_NAME=createDllHost -sENVIRONMENT=web,node \
  -sASYNCIFY=1 -sASYNCIFY_IMPORTS=next_request '-sASYNCIFY_REMOVE=cpui386_*,fpu_*' \
  -sASYNCIFY_STACK_SIZE=262144 -sSTACK_SIZE=1MB -sALLOW_MEMORY_GROWTH=1 -sINITIAL_MEMORY=160MB \
  -sFORCE_FILESYSTEM=1 -sEXIT_RUNTIME=0 -sEXPORTED_FUNCTIONS=_serve,_malloc,_free \
  '-sDEFAULT_LIBRARY_FUNCS_TO_INCLUDE=$stringToNewUTF8' -sEXPORTED_RUNTIME_METHODS=FS
