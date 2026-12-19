- **KiriKiri2/TJS2**: add regex literal support to the dependency-free
  host-CRuby tree-walk lexer/parser seed (`scripts/tjs2/tjs_lexer.rb`,
  `scripts/tjs2/tjs_parser.rb`): `/pattern/flags` now lexes as a `:regex`
  token (with correct division-vs-regex disambiguation based on expression
  context) and parses to a `[:regex, ...]` node, raising a structured
  `InterpreterError` at eval. Adds focused `scripts/tjs2/testbed_check.rb`
  assertions. RegExp execution, classes, `new`, prototypes, krkr builtins
  and KAG3 embedding remain explicit structured residuals.
