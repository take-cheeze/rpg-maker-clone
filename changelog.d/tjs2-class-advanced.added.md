- **KiriKiri2/TJS2**: add property getter/setter and `super`/inheritance
  support to the dependency-free host-CRuby tree-walk evaluator seed
  (`scripts/tjs2/tjs_parser.rb`, `scripts/tjs2/tjs_interpreter.rb`):
  `property name { getter() {...} setter(v) {...} }` dispatches reads to
  the getter and writes to the setter, and `class Derived extends Base` with
  `super.method()`/`super.Base()` looks up methods in the parent class.
  Adds focused `scripts/tjs2/testbed_check.rb` assertions.
