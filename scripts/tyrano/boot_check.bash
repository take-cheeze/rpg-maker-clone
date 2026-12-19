#!/usr/bin/env bash

# Optional real-browser boot/readiness probe for a TyranoScript web game.
#
# This is an OPTIONAL runner and a scaffold. The committed
# scripts/tyrano/fixtures/sample-tyrano is a layout MARKER (its tyrano/tyrano.js
# is an empty placeholder containing "SYNTHETIC LAYOUT MARKER"), NOT a real
# TyranoScript SDK or game, and CRuby/CI has no headless Chrome and no network.
# So when a real bed or the wasm/browser host pieces are absent this MUST print
# one skip line and exit 0 -- it is never a ruby-checks gate and must not make
# `pre-commit`/CI fail.
#
# A real run needs ALL of:
#   1. a real TyranoScript game/SDK bed: index.html + data/scenario/*.ks and a
#      real tyrano/tyrano.js (or js/tyrano.js) engine -- not the committed
#      synthetic marker and not a copy of it;
#   2. scripts/serve.rb, the static server that adds COOP/COEP and the
#      .js/.wasm MIME types an Emscripten/wasm page needs;
#   3. scripts/cors-proxy (a deployed Cloudflare Worker; ALLOWED_HOSTS /
#      AUTH_KEY / ALLOWED_ORIGINS locked -- the WebHost planner only builds the
#      "?url=" prefix and never holds the AUTH_KEY secret);
#   4. the headless-Chrome smoke scripts/wasm/browser_smoke.mjs, plus node and
#      a Chrome/Chromium binary.
#
# Difference found against the #3930 conceptual map (FOLLOW THE CODE, not the
# map): scripts/wasm/browser_smoke.mjs is NOT a generic static-site smoke. It
# serves a page directory plus a project zip from one origin and drives the
# mruby-mvjs/mrbbc wasm LOADER page: it navigates to
# /index.html?url=<encoded game.zip>, presses keys over the Chrome DevTools
# Protocol, and asserts on the page's #log and Module.rpgFrames. A vanilla
# TyranoScript static bed (index.html + tyrano.js + data/scenario, with no zip
# loader and no rpgFrames counter) does not satisfy that contract. The real
# Tyrano CDP/zip-adapter smoke is therefore residual; the "present" branch
# below encodes the intended serve.rb launch and a direct headless-Chrome
# navigation, but does NOT claim tyrano.js/JS/wasm ran a game.
#
# Usage:
#   TYRANO_BED=/path/to/game ./scripts/tyrano/boot_check.bash [bed_dir]
#   ./scripts/tyrano/boot_check.bash /path/to/game
# With no bed it defaults to data/tyrano-sample (a downloaded, non-committed
# bed, the same way scripts/mz/boot_check.bash skips an unfetched corescript).

set -eu -o pipefail

cd "$(dirname "$0")/../.."

BED="${1:-${TYRANO_BED:-data/tyrano-sample}}"
MARKER_SENTINEL='SYNTHETIC LAYOUT MARKER'

missing=""
engine=""

# --- 1. a real, runnable TyranoScript bed (not the synthetic marker) ---------
if [ ! -d "$BED" ]; then
  missing="bed"
else
  if [ ! -f "$BED/index.html" ] || [ ! -d "$BED/data/scenario" ]; then
    missing="bed-layout"
  fi

  for c in "$BED/tyrano/tyrano.js" "$BED/js/tyrano.js"; do
    if [ -f "$c" ]; then
      engine="$c"
      break
    fi
  done

  if [ -z "$engine" ]; then
    missing="${missing:+$missing,}engine"
  elif grep -q "$MARKER_SENTINEL" "$engine" 2>/dev/null; then
    # The committed fixture (and any copy of it) is an empty layout stub, not
    # the vendored SDK; never try to boot it as if it were a real engine.
    missing="${missing:+$missing,}marker-fixture"
  fi
fi

# --- 2-4. the wasm/browser host pieces (committed code + local binaries) -----
[ -f scripts/serve.rb ] || missing="${missing:+$missing,}serve.rb"
[ -f scripts/cors-proxy/worker.js ] || missing="${missing:+$missing,}cors-proxy"
[ -f scripts/wasm/browser_smoke.mjs ] || missing="${missing:+$missing,}browser_smoke.mjs"

if ! command -v node >/dev/null 2>&1; then
  missing="${missing:+$missing,}node"
fi

CHROME_BIN="${CHROME:-}"
if [ -z "$CHROME_BIN" ]; then
  for c in google-chrome chromium chromium-browser chrome; do
    if command -v "$c" >/dev/null 2>&1; then
      CHROME_BIN="$c"
      break
    fi
  done
fi
if [ -z "$CHROME_BIN" ]; then
  missing="${missing:+$missing,}chrome"
fi

# --- skip path: the only branch exercised in CRuby/CI ------------------------
if [ -n "$missing" ]; then
  echo "skipped: no TyranoScript bed/Chrome/wasm host"
  exit 0
fi

# --- everything present: encoded future real run (residual adapter) ----------
# Unreachable in CI (no real SDK/Chrome). This encodes the intended browser
# path as a readiness scaffold; the Tyrano-specific browser_smoke/CDP adapter,
# a real game.zip/loader page and the deployed cors-proxy prefix/key are not
# yet wired (see the header and the PR residual list).
PORT="${TYRANO_PORT:-8123}"
# Deployed cors-proxy worker origin, e.g. https://<worker>.workers.dev. NEVER put
# the AUTH_KEY secret in this file or in the origin; the page/operator supplies
# the key out of band at run time.
PROXY_ORIGIN="${TYRANO_PROXY_ORIGIN:-}"

echo "== TyranoScript browser boot probe: $BED"
echo "   serve.rb static root on :$PORT (COOP/COEP + .js/.wasm MIME); chrome: $CHROME_BIN"
if [ -n "$PROXY_ORIGIN" ]; then
  echo "   cross-origin archives/assets via cors-proxy prefix: $PROXY_ORIGIN/?url="
fi

# Static host: serve the bed root with the same server/headers a real wasm page
# uses. Backgrounded and torn down on exit.
ruby scripts/serve.rb "$BED" --port "$PORT" &
serve_pid=$!
cleanup() {
  kill "$serve_pid" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

# Bounded wait for serve.rb to accept connections (bash /dev/tcp; no curl).
ready=0
for _ in $(seq 1 50); do
  if (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; then
    ready=1
    break
  fi
  sleep 0.2
done
if [ "$ready" != "1" ]; then
  echo "FAILED: serve.rb did not start on port $PORT" >&2
  exit 1
fi

# browser_smoke.mjs only fits the mvjs/mrbbc zip-loader page (?url=game.zip +
# Module.rpgFrames). Use it when the bed actually provides that contract; a
# vanilla TyranoScript static bed is instead loaded directly in headless
# Chrome to prove the static index serves -- a navigation/readiness check only,
# NOT a claim that tyrano.js ran the game or that tags/storage/assets work.
if [ -f "$BED/game.zip" ] && grep -q 'rpgFrames\|?url=' "$BED/index.html" 2>/dev/null; then
  node scripts/wasm/browser_smoke.mjs \
    --page "$BED" --zip "$BED/game.zip" \
    --seconds "${TYRANO_SMOKE_SECONDS:-30}" --min-frames 0
else
  echo "note: $BED is a vanilla TyranoScript static bed; browser_smoke.mjs targets the"
  echo "      mvjs zip-loader page, so the full tag/localStorage/wasm smoke is residual."
  "$CHROME_BIN" --headless=new --no-sandbox --disable-gpu \
    --autoplay-policy=no-user-gesture-required --virtual-time-budget=5000 \
    --dump-dom "http://127.0.0.1:$PORT/index.html" >/dev/null
  echo "note: headless Chrome loaded the served index (navigation only; no JS/wasm pass asserted)."
fi

echo "tyrano boot check (browser scaffold): OK"
exit 0
