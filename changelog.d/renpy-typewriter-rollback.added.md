- **Ren'Py** typewriter text: `preferences.text_cps` / `config.default_text_cps`,
  `{cps=N}` / `{cps=*N}` and `Character(what_slow_cps=)` type a line out
  (confirm shows the rest; `{w=N}`, `{nw}` and auto-forward wait for it).
  Rollback also restores music, shown screens and label-parameter scopes,
  saves keep those scopes, and a side image that fails to load is logged
  once. Covered by `scripts/renpy/testbed_check.rb`.
