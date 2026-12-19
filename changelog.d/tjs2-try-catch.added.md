- **KiriKiri2/TJS2**: add `try`/`catch`/`finally`/`throw` to the dependency-free
  host-CRuby tree-walk evaluator seed (`scripts/tjs2/tjs_parser.rb`,
  `scripts/tjs2/tjs_interpreter.rb`): try body with catch (param bound to the
  thrown value) and finally (always runs), plus throw. Adds focused
  `scripts/tjs2/testbed_check.rb` assertions. Classes, prototypes, krkr
  builtins and KAG3 embedding remain explicit structured residuals.
