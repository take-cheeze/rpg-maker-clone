- **KiriKiri2/TyranoScript**: broaden the static KAG-family `.ks`
  parser/probe for common real KAG3/Tyrano scenario surface without executing
  it. `&`/`*` TJS/value-ref markers are preserved as raw text/attr data (e.g.
  `&f.name`, `storage="&sf.file"`, `exp="&x"`, bare `target=*common`); quoted
  attributes now tolerate escaped quotes and nested commas/`=`/colons/parens/
  brackets, with single+double quotes, valueless flags, trailing commas/spaces,
  mixed text/tags per line and CRLF/CR normalisation. Flow/choice/wait and
  control/loop/macro/eval tags (`jump call return link button choice cm er p`
  `if elsif else endif loop endloop macro endmacro eval`) are recorded as
  generic name+raw-attr nodes for gap logs, archive/scenario inspection and
  the Tyrano adapter. Adds a synthetic `scripts/kag/fixtures/coverage.ks` and
  additive `scripts/kag/testbed_check.rb` assertions; the existing sample.ks
  11-node checks stay green. Parse/tokenize only: the standalone Ruby
  runner/interpreter was dropped in #3954 and is not revived -- KAG flow
  belongs to TJS2/KAG3 + krkr and the Tyrano JS/web host, with no
  eval/send/const_get and no expression, variable, macro or conditional
  execution.
