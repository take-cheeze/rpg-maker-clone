- **KiriKiri2/TJS2**: add an additive dependency-free host-CRuby
  KAG-to-TJS2 expression bridge (`scripts/kag/kag_tjs_bridge.rb`) over the
  static `.ks` parser and the merged TJS2 tree-walk runtime: extract
  KAG/Tyrano expression markers from parsed nodes and attrs (`exp="..."`,
  leading `&` TJS-expression and `*` value-ref prefixes, including
  `[eval exp="..."]`), strip only the KAG marker wrappers, and evaluate the
  inner TJS2 source with the `f`/`sf`/`tf`/`mp` variable dictionaries as root
  Hash scopes (member/index reads and writes, comparisons and arithmetic).
  Jump/call, line labels, `*label` file destinations, macros and tag-builtin
  forms stay structured residuals (there is no revived KAG scenario control
  runner, krkr builtins or native media); a single expression's narrow
  parse/`InterpreterError` is a recoverable failure result rather than a
  broad rescue, and embedded/non-simple marker positions are not inline
  executed. New synthetic standalone check
  `scripts/kag/tjs_bridge_check.rb`; the parser/testbed and tjs2 internals
  are unchanged.
