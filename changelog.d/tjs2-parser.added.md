- **KiriKiri2/TJS2**: add the first host-CRuby TJS2 (`.tjs`) foundation: a
  dependency-free lexer (`//` and `/* */` comments, numbers, strings,
  identifiers/keywords, common operators and tolerant unknown tokens) and a
  recursive-descent parser/AST for the ECMAScript-like common core (blocks,
  `var`, `if/else`, `while`/`for`, `return`, functions, calls/`new`,
  member/index, Array/Object literals and binary/unary/assignment), plus a
  tiny safe tree-walk evaluator seed, a synthetic fixture and
  `scripts/tjs2/testbed_check.rb`; no krkr builtins/runtime, TJS2
  OO/accessors/Dictionary execution, KAG embedding, bytecode/encryption or
  native/build_config integration yet.
