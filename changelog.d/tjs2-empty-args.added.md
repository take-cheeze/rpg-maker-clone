- **KiriKiri2/TJS2**: allow empty arguments and parameters (void) in the
  dependency-free host-CRuby tree-walk parser seed
  (`scripts/tjs2/tjs_parser.rb`, `scripts/tjs2/tjs_interpreter.rb`): an
  empty argument or parameter now parses as a void (nil) value instead of a
  parse error, matching TJS2 test code such as `f(, 5)`. Adds focused
  `scripts/tjs2/testbed_check.rb` assertions.
