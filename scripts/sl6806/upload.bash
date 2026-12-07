#!/usr/bin/env bash
# Writes the SL6806 game firmware to a P20 Player in USB bootloader mode and starts it: xip.bin and game.bin go to
# the SPI flash at 0x10000 (over the vendor's FIRM, PICS and FONT partitions), then payload.bin is run from RAM.
# Only the sectors that changed are rewritten, and each is read back. With the DEV=1 firmware running, type `release`
# in scripts/sl6806/monitor.bash first: the upload then needs no power cycle (app/sl6806/README.md).
#
#   scripts/sl6806/upload.bash [APP_BUILD_DIR, default ./build-sl6806/app]
#   scripts/sl6806/upload.bash --backup FILE        read the whole 4 MiB flash into FILE first (do this once)
#   scripts/sl6806/upload.bash --restore FILE       write FILE's 0x10000..0x3F9000 back (the stock firmware)
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tool_dir="$root/3rd/sl6806/3rd/smartlink_flash"
tool="${SMTLINK_DUMP:-$tool_dir/smtlink_dump}"
if [ ! -x "$tool" ]; then
  git -C "$root/3rd/sl6806" submodule update --init 3rd/smartlink_flash
  make -C "$tool_dir"
fi
# A slow sector erase can outlast smtlink_dump's default 1 s USB timeout, and a timed-out command leaves the player
# deaf until it is power-cycled.
dump() { "$tool" chip 6806 timeout 5000 "$@"; }

# The region this firmware owns: everything between the partition table and the TONE/PSMP tail.
base=0x10000
limit=0x3F9000

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

write_region() {  # FILE: written at $base, read back and compared
  local img="$1" size
  size=$(stat -c %s "$img")
  [ "$size" -le $((limit - base)) ] || { echo "error: $img is $size bytes, over the $((limit - base)) the flash has" >&2; exit 1; }
  dump init read_flash $base "$size" "$work/back.bin"
  if cmp -s "$img" "$work/back.bin"; then
    echo "flash 0x$(printf %x $base)..0x$(printf %x $((base + size))) already holds it"
    return
  fi
  # Only the runs of 4 KiB sectors that differ are erased, written (smtlink_dump's write_flash ignores its file-offset
  # argument, so each run goes in as a file of its own) and read back.
  local runs
  runs=$(python3 -I - "$img" "$work/back.bin" <<'PY'
import sys
a = open(sys.argv[1], 'rb').read()
b = open(sys.argv[2], 'rb').read()
n = (len(a) + 4095) // 4096
diff = [a[i * 4096:(i + 1) * 4096] != b[i * 4096:(i + 1) * 4096] for i in range(n)]
i = 0
while i < n:
    if diff[i]:
        j = i
        while j < n and diff[j]:
            j += 1
        print(i * 4096, min(j * 4096, len(a)) - i * 4096)
        i = j
    else:
        i += 1
PY
)
  local off len at
  while read -r off len; do
    at=$((base + off))
    dd if="$img" of="$work/run.bin" bs=4096 skip=$((off / 4096)) count=$(((len + 4095) / 4096)) status=none
    truncate -s "$len" "$work/run.bin"
    dump init erase_flash $at $(((len + 4095) / 4096 * 4096)) write_flash $at 0 "$len" "$work/run.bin" \
      read_flash $at "$len" "$work/run_back.bin"
    cmp "$work/run.bin" "$work/run_back.bin" || { echo "error: flash 0x$(printf %x $at) does not read back as written" >&2; exit 1; }
    echo "flash 0x$(printf %x $at)..0x$(printf %x $((at + len))) written and verified"
  done <<< "$runs"
}

case "${1:-}" in
--backup)
  dump init flash_id read_flash 0 4M "${2:?--backup FILE}"
  exit 0 ;;
--restore)
  src="${2:?--restore FILE}"
  [ "$(stat -c %s "$src")" = 4194304 ] || { echo "error: $src is not a 4 MiB flash dump" >&2; exit 1; }
  dd if="$src" of="$work/region.bin" bs=4096 skip=$((base / 4096)) count=$(((limit - base) / 4096)) status=none
  write_region "$work/region.bin"
  echo "stock firmware restored; power-cycle the player"
  exit 0 ;;
esac

app="${1:-$root/build-sl6806/app}"
[ -x "$(command -v python3)" ] || { echo "error: python3 is needed to compare the flash" >&2; exit 1; }
for f in payload.bin xip.bin game.bin; do
  [ -s "$app/$f" ] || { echo "error: no $app/$f (scripts/sl6806/build.bash BUILD_DIR GAME_DIR)" >&2; exit 1; }
done
# xip.bin padded to whole sectors: the linker puts the game image (__wio_game_rom_base) on the next 4 KiB boundary.
cp "$app/xip.bin" "$work/region.bin"
truncate -s $((($(stat -c %s "$app/xip.bin") + 4095) / 4096 * 4096)) "$work/region.bin"
cat "$app/game.bin" >> "$work/region.bin"
truncate -s $((($(stat -c %s "$work/region.bin") + 4095) / 4096 * 4096)) "$work/region.bin"
write_region "$work/region.bin"
dump simple_exec 0x820000 "$app/payload.bin"
echo "started (a DEV=1 build keeps USB: scripts/sl6806/monitor.bash; the takeover build answers again only after a power cycle into bootloader mode)"
