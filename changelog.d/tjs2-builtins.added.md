- **KiriKiri2/TJS2**: add krkr builtins to the dependency-free host-CRuby
  tree-walk evaluator seed (`scripts/tjs2/tjs_interpreter.rb`): `Debug.message`
  (log to stderr), `Scripts.execStorage`/`Scripts.dump` (structured
  `InterpreterError` residual), and Dictionary methods dispatched on Hash
  receivers (`count`, `clear`, `remove`, `assign`). Adds focused
  `scripts/tjs2/testbed_check.rb` assertions. Classes, `new`, prototypes,
  full coercion, krkr builtins beyond these, and KAG3 embedding remain
  explicit structured residuals.
