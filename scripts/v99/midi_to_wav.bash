#!/usr/bin/env bash
# Convert an RPG Maker 2000 game's MIDI BGMs to 8 kHz mono WAV so the V99's
# ADPCM mixer can play them. Needs fluidsynth (or timidity) and a SoundFont.
#
# Usage: scripts/v99/midi_to_wav.bash GAME_DIR SOUNDFONT.sf2 [OUT_DIR]
set -euo pipefail
game="${1:?game dir}"
sf2="${2:?soundfont}"
out="${3:-$game/Music_wav}"
mkdir -p "$out"
if command -v fluidsynth >/dev/null; then
  render() { fluidsynth -ni "$sf2" "$1" -F "$2" -r 8000 2>/dev/null; }
elif command -v timidity >/dev/null; then
  render() { timidity -Ow -s 8000 -o "$2" "$1" 2>/dev/null; }
else
  echo "need fluidsynth or timidity" >&2; exit 1
fi
for mid in "$game"/Music/*.mid; do
  [ -f "$mid" ] || continue
  name=$(basename "$mid" .mid)
  wav="$out/$name.wav"
  if render "$mid" "$wav"; then
    echo "converted $name"
  else
    echo "FAILED $name" >&2
  fi
done
echo "done"
