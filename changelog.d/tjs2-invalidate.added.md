- **KiriKiri2/TJS2**: add `invalidate` statement to the dependency-free
  host-CRuby tree-walk evaluator seed (`scripts/tjs2/tjs_parser.rb`,
  `scripts/tjs2/tjs_interpreter.rb`): `invalidate obj` invokes the object's
  `finalize` method if defined. Also scopes method/constructor execution to
  inherit the global scope so builtins (Debug, etc.) are reachable. Adds
  focused `scripts/tjs2/testbed_check.rb` assertions.
