- **Ren'Py** Python subset: generators (`yield`, `yield from`, run eagerly
  up to 1000 values), `iter()`/`next()` and `__next__` iterators,
  `__hash__`/`__eq__` objects as dict keys, exception classes as values
  (`isinstance(e, ValueError)`, `type(x)`, `issubclass`), `str.partition`/
  `rpartition`/`splitlines`/`expandtabs` and Python 3 `round` with
  `ndigits`. Save slots keep shared references and cycles (older saves
  still load).
