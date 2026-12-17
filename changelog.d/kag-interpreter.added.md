- **KiriKiri2/TyranoScript**: add a conservative structural KAG-family
  scenario runner over the merged `.ks` parser (`scripts/kag/kag_runner.rb`):
  label index, `[jump]`/`[call]`/`[return]` control with a call stack, and an
  ordered text/generic-tag/wait (`[cm]`/`[er]`/`[p]`) event trace for a future
  host/tag bridge, executed headless with a null sink. Unsupported TJS
  expressions, conditionals, variables, loops and macros are reported as
  structured residuals and stop the run rather than being evaluated or
  mis-executed; covered by `scripts/kag/interpreter_check.rb` and a synthetic
  `fixtures/runner.ks`. No game tag builtins, TJS2, or krkr/Tyrano runtime.
