- **KiriKiri2/TyranoScript**: add a pure, no-network `Tyrano::WebHost`
  planner/adapter that maps the merged `HostBridge` contract
  (`load_scenario`, `tag_call`, `storage_get/set`, `asset_url`) onto the real
  browser path found in-repo -- `scripts/serve.rb` static fetch URLs with its
  COOP/COEP + `.js`/`.wasm` MIME assumptions, an optional
  `scripts/cors-proxy` `?url=` prefix applied only to a cross-origin,
  allow-listed host (same-origin, unconfigured and disallowed targets are
  never proxied), and namespaced `localStorage` keys -- plus
  `scripts/tyrano/web_host_check.rb`, a static conformance/layout check over
  the synthetic fixture, and a skip-safe `scripts/tyrano/boot_check.bash`
  readiness runner that only invokes serve.rb + cors-proxy +
  `scripts/wasm/browser_smoke.mjs` + headless Chrome when a real TyranoScript
  bed and host exist (it exits 0 with a skip message in CRuby/CI). No
  `tyrano.js`/JS/wasm is vendored or executed; the real SDK/free-game bed,
  browser/QuickJS run, tag/component/plugin bridge and saves are residual.
