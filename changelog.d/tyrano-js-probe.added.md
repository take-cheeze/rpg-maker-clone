- **KiriKiri2/TyranoScript**: start the TyranoScript (`tyrano.js` web VN
  engine) stream with an isolated, dependency-free CRuby probe for the
  TyranoScript v5 SDK/game layout (`index.html`, `data/scenario/*.ks`, the
  `tyrano/` + `js/` engine dirs and `plugins/`), sorted `.ks` scenario
  discovery parsed through the shared KAG lexer, and a `Tyrano::HostBridge`
  adapter contract with an in-memory null host (`load_scenario`, `tag_call`,
  `storage_get/set`, `asset_url`), plus a synthetic fixture and
  `scripts/tyrano/testbed_check.rb`. The probe maps the two real JS hosts the
  engine plugs into -- the embedded quickjs-ng/mruby-mvjs native/wasm host and
  the `scripts/wasm` + `scripts/serve.rb` + `scripts/cors-proxy` browser host --
  but vendors and executes no `tyrano.js` yet; real SDK/JS execution,
  tag/components, assets and saves are residual.
