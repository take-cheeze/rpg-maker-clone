- **KiriKiri2/TJS2**: add `&`/`*` reference and dereference semantics to the
  dependency-free host-CRuby tree-walk evaluator seed
  (`scripts/tjs2/tjs_interpreter.rb`): `&var` takes a reference (scope + name),
  `*ref` reads through it, and `*ref = value` writes through it. Adds focused
  `scripts/tjs2/testbed_check.rb` assertions.
