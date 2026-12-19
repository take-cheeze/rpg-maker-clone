- **KiriKiri2/TJS2**: extend the dependency-free host-CRuby tree-walk parser seed
  (`scripts/tjs2/tjs_parser.rb`, `scripts/tjs2/tjs_lexer.rb`) with constructs
  found in the KRKRZ `test_scripts` corpus: `void` as a standalone literal
  (undefined), the `property` keyword as a structured residual, `&`/`*`
  address-of/dereference as parsed (but unexecuted) unary operators,
  `incontextof` as a parsed binary operator (residual at eval), and the
  colon-separated Dictionary literal form `%[key: value, ...]`. Adds focused
  `scripts/tjs2/testbed_check.rb` assertions. Classes, `new`, prototypes,
  Dictionary methods, krkr builtins and KAG3 embedding remain explicit
  structured `InterpreterError`/residual.
