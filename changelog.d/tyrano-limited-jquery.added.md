- **Tyrano (mvjs)**: add a limited jQuery-compatible DOM shim
  (`Tyrano::JQUERY_SHIM_JS`) installed before the TyranoScript engine scripts —
  a small DOM tree with HTML parsing and selectors, the jQuery subset the
  engine's core calls, events, and local-file `$.ajax`/`$.getScript` — so the
  fetched jQuery 3.6 is no longer loaded by `data/tyrano-sample`.
