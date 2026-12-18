- **Ren'Py**: an unresolvable DIRECT screen-class/displayable constructor call
  in a screen-language block or dict (the Katawa Shoujo
  `LanguageInformation("Deutsch", "de", "Anna", True)` residual; synthetic
  `UnknownWidget("x")` in tests) is characterized as an intentional recovered,
  logged skip rather than a fatal screen error or a force-rendered placeholder:
  an `add UnknownWidget(...)` child lays out as an empty box through the existing
  `displayable_of`/`Expr.value` boundary, and a screen `python`/`$` dict statement
  is skipped per-statement by `Python.run`
  (`[RENPY-PY] skipped: ...} (call to ... not supported)`) while the rest of the
  screen keeps laying out; a comment at the screen `:add`/`displayable_of`
  boundary documents the recovery. Focused CRuby tests lock the behavior and the
  strict controls: the same direct call outside screen/displayable/transition
  capture still raises `UnsupportedCall` at `Expr.evaluate` and skips to nil at
  `Expr.value`/an ordinary function call (no placeholder leaks; `Expr.call`'s
  final raise is untouched), and method/value dispatch (`recv.foo()`) is never
  deferred even with the defer context on. No KS names are whitelisted and there
  is no `LanguageInformation` class, ATL `Dissolvemove` factory,
  `SoundTransition`/`super()` subclass, or broad rescue.
