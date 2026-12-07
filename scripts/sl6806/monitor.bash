#!/usr/bin/env bash
# The serial monitor for the DEV=1 SL6806 firmware (app/sl6806/README.md): 3rd/sl6806's tools/sl6806-monitor, whose
# every poll runs one engine step on the player. A step can outlast smtlink_dump's 1 s USB timeout (the engine's boot
# steps do), and a transfer the host gives up on leaves the player deaf, so its smtlink_dump runs with a 30 s one.
#
#   scripts/sl6806/monitor.bash [APP_DEV_BUILD_DIR, default ./build-sl6806/app-dev] [sl6806-monitor options]
# Type `release` (and Enter) before scripts/sl6806/upload.bash to stop the engine and hand the flash back.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
app="${1:-$root/build-sl6806/app-dev}"
shift || true
tool="${SMTLINK_DUMP:-$root/3rd/sl6806/3rd/smartlink_flash/smtlink_dump}"
[ -x "$tool" ] || { echo "error: no $tool (scripts/sl6806/upload.bash builds it)" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# sl6806-monitor runs `TOOL chip 6806 ...`; the timeout command has to follow the chip one.
cat > "$work/smtlink_dump" <<EOF
#!/bin/sh
[ "\$1" = chip ] && { c="\$1 \$2"; shift 2; exec "$tool" \$c timeout 30000 "\$@"; }
exec "$tool" "\$@"
EOF
chmod +x "$work/smtlink_dump"

# The console's address comes from the ELF's symbols.
"${NM:-${PLATFORMIO_CORE_DIR:-$HOME/.platformio}/packages/toolchain-gccarmnoneeabi/bin/arm-none-eabi-nm}" "$app/sl6806_game.elf" > "$work/game.sym"
"$root/3rd/sl6806/tools/sl6806-monitor" --tool "$work/smtlink_dump" --no-sudo "$@" "$work/game.sym"
