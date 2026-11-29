#!/usr/bin/env bash
# A microSD card image with a game in its /rpg2k, for the Wio's Renode SD card model (scripts/wio/renode_game.bash,
# scripts/wio/renode_play.bash): GAME_DIR as game_rom.rb would pack it (no audio, no Windows binaries), FAT16, with
# (pack) or without (nopack) its wio_bitmaps.bin (scripts/wio/sd_bitmaps.rb). Prints the image's size in bytes.
#
# Usage: scripts/wio/renode_card.bash GAME_DIR IMAGE pack|nopack
set -euo pipefail

[[ $# -eq 3 && ($3 == pack || $3 == nopack) ]] || { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
game=$1 img=$2 mode=$3
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
card=$work/card
mkdir -p "$card"
for f in "$game"/*; do
  case $(basename "$f") in Music | Sound | Movie | *.exe | *.EXE | *.dll | *.DLL) continue ;; esac
  cp -r "$f" "$card/"
done
[[ $mode == pack ]] && ruby "$repo_root/scripts/wio/sd_bitmaps.rb" "$card" >&2
mb=$(($(du -sm "$card" | cut -f1) * 5 / 4 + 16))
dd if=/dev/zero of="$img" bs=1M count="$mb" status=none
# mtools and dosfstools, else from nixpkgs (as scripts/wio/renode_sdcard.bash does).
fat() { if command -v mkfs.vfat >/dev/null && command -v mcopy >/dev/null; then "$@"; else nix-shell -p dosfstools mtools --run "$(printf '%q ' "$@")"; fi; }
fat mkfs.vfat -F 16 -n WIOSD "$img" >/dev/null
fat env LC_ALL=C.UTF-8 mcopy -s -i "$img" "$card" ::/rpg2k
echo $((mb * 1024 * 1024))
