- **Ren'Py**: an unresolvable direct call (`WipeMove(0.5)`, `Wait(0)`) evaluated
  while building a known transition/displayable capture's arguments
  (`MultipleTransition`, `ImageDissolve`, ...) is kept as a logged lazy
  placeholder whose source text round-trips through the captured transition ref,
  so Katawa Shoujo `MultipleTransition`/`ImageDissolve` definitions bind and
  degrade headless instead of skipping the whole define on the unknown call.
  Ordinary call/name evaluation outside that captured argument context stays
  strict (the error still raises and skips); no KS-specific names are whitelisted
  and there is no broad NameError/StandardError rescue.
