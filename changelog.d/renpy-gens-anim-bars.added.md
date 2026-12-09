- **Ren'Py**: paused generators close as CPython closes them (a returning
  call's dropped locals at the return, a finished block's leftovers at its
  end, an abandoned block's after every `finally`, innermost frame first),
  and one held only inside a stored `zip`/`map`/`filter`/`enumerate`/
  `islice` is kept. `AnimatedValue` bars animate from `old_value` over
  `delay` in shown and called screens; `renpy.input(with_none=...)` and
  `config.implicit_with_none` decide its `with None`. New in python blocks:
  `pow`, `callable`, `print` (to the log), `random`/`renpy.random`
  `shuffle`/`sample`/`uniform`/`randrange`, `math.floor/ceil/sqrt`,
  `dict.fromkeys`, `dict.popitem`, `str.rsplit`, `split` with `maxsplit`,
  `casefold`, `removeprefix`/`removesuffix`, `isnumeric`/`isdecimal`.
