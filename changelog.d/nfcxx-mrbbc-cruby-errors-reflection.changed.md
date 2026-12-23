- **mrbbc runtime** (`3rd/nfcxx` bumped to `d2b510436`): argument errors read as CRuby's
  (`expected 0..3`, `missing keywords: :k, :j`, `; required keyword: k`), `lambda { }` checks
  its arity, a kept blockless `each`/`map` is an Enumerator (`e.next`), an exception keeps a
  message that is not a String, `attr_*` return their method names, and `method_defined?`,
  `instance_methods` and `respond_to?` answer for the core classes. An alias of a builtin
  that the class then overrides (`alias old_to_s to_s`) no longer crashes.
