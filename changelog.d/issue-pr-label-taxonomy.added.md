- Issues and pull requests now carry a **label taxonomy**: `engine:` (2000,
  2003, XP, VX, VX Ace, MV, MZ), `platform:` (wasm, terminal, linux, windows,
  psp, wio, other), `component:` (graphics, audio, input, the mruby and JS
  runtimes, data, save, events, scenes, battle, build, ci, docs, tooling),
  `type:` and `status:`. `.github/labels.yml` is the source of truth and is
  applied by `scripts/sync_github_labels.rb`. The new issue forms set their
  `type:` label and ask for Engine / Platform / Component; the rest is
  labelled by hand. `scripts/label_config_check.rb` (run from pre-commit)
  validates the definitions. See `docs/labels.md`.
