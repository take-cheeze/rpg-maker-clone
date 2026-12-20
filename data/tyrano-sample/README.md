# TyranoScript test-bed (`data/tyrano-sample`)

A tiny, hand-authored TyranoScript **v6** project used to exercise the Tyrano
host path (`mruby-mvjs`'s `Tyrano` class and the Tyrano browser/wasm probe in
`scripts/tyrano/`).

## What is committed vs fetched

Only our authored project files live in git:

- `index.html` — the page shell, with the SDK's script load order
  (`tyrano/tyrano.js`, `tyrano/plugins/kag/*.js`, ...). `$`/`jQuery` and the
  DOM come from Tyrano's limited host shim (`mruby-mvjs/mrblib/tyrano.rb`), not
  the fetched jQuery.
- `data/scenario/first.ks` — a minimal KAG scenario.

The **engine is not committed**. `scripts/download/tyrano-corescript.bash`
fetches upstream `ShikemokuMK/tyranoscript` and copies into this directory:

- `tyrano/**` — the TyranoScript engine, its vendored libraries and KAG
  plugins;
- `data/system/Config.tjs`, `data/system/KeyConfig.js` — the SDK's default
  system config, which the engine loads at boot (`Config.tjs` supplies
  `scWidth`/`scHeight` and the rest of the game settings).

Upstream's licence (`LICENCE.txt`) forbids redistributing TyranoScript itself,
so the engine is fetched as an uncommitted test fixture, never committed here —
the same arrangement as `data/mz-sample`. See this directory's `.gitignore`.

## Checks

`scripts/tyrano/testbed_check.rb data/tyrano-sample` parses every scenario
through the shared KAG lexer with the CRuby null host (no JS executed). With the
engine fetched, `scripts/tyrano/boot_check.bash data/tyrano-sample` is the
optional browser boot probe.
