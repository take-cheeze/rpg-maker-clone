- **KiriKiri2/TyranoScript**: add a dependency-free, host-side save/storage
  adapter (`Tyrano::SaveBridge`) on top of the merged `HostBridge`/`NullHost`/
  `Tyrano::WebHost` contract. It plans namespaced `save_<slot>`/`config`
  localStorage keys aligned with the WebHost namespace (default `tyrano:`, so
  slots and beds/namespaces never collide), builds a deterministic versioned
  host save envelope (`tyrano-host-save` v1) with a pure-Ruby dump/load
  round-trip, performs set/get + slot listing through `NullHost` and returns
  planned setItem/getItem/list descriptors through the `WebHost` planner, and
  raises a narrow `Tyrano::SaveBridge::FormatError` (never a raw crash or
  eval) for unknown/corrupt envelopes. Adds
  `scripts/tyrano/save_bridge_check.rb` over synthetic in-test envelopes plus a
  committed synthetic fixture and the skip-safe `boot_check.bash` runner. No
  real `tyrano.js` save format, JS/wasm/tag/plugin execution, localStorage I/O,
  SDK or network is involved; the real browser/QuickJS host, tag/component
  bridge and save-format/variable I/O against `tyrano.js` remain residual.
