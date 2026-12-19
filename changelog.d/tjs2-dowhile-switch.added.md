- **KiriKiri2/TJS2**: add `do...while` loops and `switch`/`case`/`default`
  statements to the dependency-free host-CRuby tree-walk evaluator seed
  (`scripts/tjs2/tjs_parser.rb`, `scripts/tjs2/tjs_interpreter.rb`): do-while
  runs the body before checking the condition; switch uses strict equality
  with fall-through until `break`, plus `default`. Adds focused
  `scripts/tjs2/testbed_check.rb` assertions. Classes, `try`/`catch`,
  prototypes, krkr builtins and KAG3 embedding remain explicit structured
  residuals.
