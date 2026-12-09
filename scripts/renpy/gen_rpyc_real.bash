#!/usr/bin/env bash
# Regenerates scripts/renpy/fixtures/rpyc-real/<version>/game: .rpyc files
# compiled by a real Ren'Py SDK from src/sample/*.rpy (a frozen copy of
# data/renpy-sample/game) plus scripts/renpy/fixtures/rpyc-real/src/*.rpy, read back by
# scripts/renpy/testbed_check.rb against the source parse.
#
# Committed versions: 8.5.2 (Python 3, Signature parameters, cslots) and
# 7.4.11 (Python 2, ParameterInfo, dict state), both the official SDK
# tarballs from https://www.renpy.org/dl/<version>/renpy-<version>-sdk.tar.bz2.
# For 8.5.2, more.rpyc is packed into scripts.rpa with the SDK's own
# archiver class (launcher/game/archiver.rpy).
#
# Usage: scripts/renpy/gen_rpyc_real.bash SDK_DIR VERSION
#   (SDK_DIR: an unpacked renpy-<version>-sdk; needs no display)
set -euo pipefail

sdk=$(realpath "$1")
version=$2
root=$(cd "$(dirname "$0")/../.." && pwd)
out="$root/scripts/renpy/fixtures/rpyc-real/$version/game"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/game"
cp "$root"/scripts/renpy/fixtures/rpyc-real/src/sample/*.rpy "$root"/scripts/renpy/fixtures/rpyc-real/src/*.rpy "$work/game/"
SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy "$sdk/renpy.sh" "$work" compile

rm -rf "$out"
mkdir -p "$out"
cp "$work"/game/*.rpyc "$out/"
if [ "${version%%.*}" -ge 8 ]; then
  # Run the archiver's `init python in archiver:` body outside Ren'Py, where
  # its _dict / _list are the builtins.
  python3 -I - "$sdk/launcher/game/archiver.rpy" "$out" <<'EOF'
import sys, textwrap
src = open(sys.argv[1]).read()
body = src.split("init python in archiver:", 1)[1]
ns = {"_dict": dict, "_list": list}
exec(textwrap.dedent(body), ns)
out = sys.argv[2]
a = ns["Archive"](out + "/scripts.rpa")
a.add("more.rpyc", out + "/more.rpyc")
a.close()
EOF
  rm "$out/more.rpyc"
fi
ls -l "$out"
