- **KiriKiri2/TJS2**: add default parameter values to the dependency-free
  host-CRuby tree-walk parser seed (`scripts/tjs2/tjs_parser.rb`,
  `scripts/tjs2/tjs_interpreter.rb`): `function f(a, b = 10)` and
  `f(a, b = a + 1)` (defaults may reference earlier parameters) now parse
  and evaluate, with the default applied only to missing/undefined args.
  Adds focused `scripts/tjs2/testbed_check.rb` assertions.
