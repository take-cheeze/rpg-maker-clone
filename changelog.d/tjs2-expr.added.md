- **KiriKiri2/TJS2**: add the next common-expression slice to the
  dependency-free host-CRuby tree-walk evaluator seed
  (`scripts/tjs2/tjs_interpreter.rb`): TJS2 ordered Dictionary literals
  `%[k, v, ...]` (construction plus index/member get and set, preserving
  insertion order in a Ruby Hash), ternary `?:`, nullish coalescing `??`
  (only null/undefined short-circuit, not `0`/`""`/`false`), optional
  chaining `?.` (a null/undefined receiver short-circuits member/index/call
  to undefined without raising) and exponentiation `**`. Adds the synthetic
  `scripts/tjs2/fixtures/expr.tjs` fixture and focused
  `scripts/tjs2/testbed_check.rb` assertions; `new`/classes/property
  definitions, `for...in`/`for...of`, krkr builtins and KAG3 embedding remain
  explicit structured `InterpreterError` residual.
