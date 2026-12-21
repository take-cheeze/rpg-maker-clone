- **Fixed nine `mruby-mvjs` gem-test crashes** (`MV::JS.eval failed:
  SyntaxError: unexpected end of string` on every `JQUERY_SHIM_JS` eval).
  The stylesheet parser's quote-escape check compared against a `'\\'`
  literal inside the single-quoted heredoc; mrbbc's emitter decodes that
  to a lone backslash, leaving the JS string unterminated. The check now
  compares char codes instead.
