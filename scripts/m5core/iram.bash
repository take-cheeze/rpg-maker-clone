#!/usr/bin/env bash
# Moves the engine functions every frame goes through into the ESP32's internal RAM: code in flash is read through a 32 KB
# cache, and the method lookup's table walks miss it. Sections are renamed in libmruby.a, which the next lib build undoes.
#
# Usage: scripts/m5core/iram.bash libmruby.a
set -euo pipefail

lib="$1"
tools="${PLATFORMIO_CORE_DIR:-$HOME/.platformio}/packages/toolchain-xtensa-esp-elf/bin/xtensa-esp32-elf-"
functions='kind_tag|pool_chunk_upper|nrun_name|def_pending|drow_name|ivl_key|ivar_slot_at|ivl_find|find_hit|find_sdef_cached'
functions+='|find_chain_walk|find_chain_hit|run_row|hit_def|find_obj_sdef|mrbbc_getiv_i|check_arity|find_send_from'
functions+='|mrbbc_binop|mrbbc_user_call_kw|gc_collect'

# A static function may carry GCC's suffix (find_hit$isra$0).
mapfile -t sections < <("${tools}objdump" -h "$lib" |
  awk -v re="^[.](text|literal)[.]($functions)([$][A-Za-z0-9_$]*)?\$" '$2 ~ re {print $2}' | sort -u)
if ((${#sections[@]} == 0)); then
  # A lib step that rebuilt nothing leaves them moved already.
  "${tools}objdump" -h "$lib" | grep -q ' [.]iram1[.]find_hit' && exit 0
  echo "iram: none of the functions are in $lib" >&2
  exit 1
fi
renames=()
for s in "${sections[@]}"; do
  name="${s#.*.}"
  [[ $s == .literal.* ]] && renames+=("--rename-section=$s=.iram1.$name.literal") || renames+=("--rename-section=$s=.iram1.$name")
done
"${tools}objcopy" "${renames[@]}" "$lib"
echo "iram: ${#sections[@]} sections"
