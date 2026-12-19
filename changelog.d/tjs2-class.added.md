- **KiriKiri2/TJS2**: add basic `class`/`new`/`this` support to the
  dependency-free host-CRuby tree-walk evaluator seed
  (`scripts/tjs2/tjs_parser.rb`, `scripts/tjs2/tjs_interpreter.rb`): class
  definition with fields, methods, constructor; `new ClassName(args)`
  instantiation with this-binding; method calls and field access on
  instances. Adds focused `scripts/tjs2/testbed_check.rb` assertions.
  Inheritance, properties, prototypes, krkr builtins and KAG3 embedding
  remain explicit structured residuals.
