#!/usr/bin/env bash
# The Maix Amigo's MIDI sound bank as a kflash package: scripts/m5core/sound_bank.py's
# bank, at the flash address app/wio/src/maix_audio.cxx reads (kBankAt).
#
#   scripts/maix/sound_bank.bash [SOUNDFONT.sf2 [OUT_DIR]]
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
sf2="${1:-/usr/share/sounds/sf2/TimGM6mb.sf2}"
out="${2:-$root/build-maix-sound}"

mkdir -p "$out"
python3 "$root/scripts/m5core/sound_bank.py" "$sf2" "$out/sound_bank.bin"
# 16 MB of flash, less the bank's address.
size=$(stat -c %s "$out/sound_bank.bin")
if ((size > 0x1000000 - 0x600000)); then
  echo "sound_bank: $size bytes do not fit the flash from 0x600000" >&2
  exit 1
fi
# One key a line: kflash quotes the address with a greedy match up to the
# line's last comma.
cat >"$out/flash-list.json" <<'JSON'
{
  "version": "0.1.0",
  "files": [
    {
      "address": 6291456,
      "bin": "sound_bank.bin",
      "sha256Prefix": false
    }
  ]
}
JSON
rm -f "$out/sound_bank.kfpkg"
(cd "$out" && python3 -m zipfile -c sound_bank.kfpkg flash-list.json sound_bank.bin)
echo "wrote $out/sound_bank.kfpkg"
