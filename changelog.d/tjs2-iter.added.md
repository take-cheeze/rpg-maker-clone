- **KiriKiri2/TJS2**: add `for...in` enumeration over ordered
  Dictionary/Object (and Array indices) to the dependency-free host-CRuby
  tree-walk evaluator seed (`scripts/tjs2/tjs_parser.rb`,
  `scripts/tjs2/tjs_interpreter.rb`): parse `for (var x in iterable)` /
  `for (x in iterable)`, bind the loop variable to each key (Hash keys in
  insertion order; Array indices), with `break`/`continue`/`return`
  propagation reused from the existing loop signals, plus a real `in`
  membership operator (`key in dict`, index in array). `for...of`, classes/
  `new`/prototypes, property accessors, Dictionary methods, krkr builtins
  and KAG3 embedding remain explicit structured `InterpreterError`/residual.
  Adds the synthetic `scripts/tjs2/fixtures/iter.tjs` fixture and focused
  `scripts/tjs2/testbed_check.rb` assertions (enumeration order, break/
  continue, return-in-loop, empty object, membership, null-receiver raise,
  for...of residual characterization).
