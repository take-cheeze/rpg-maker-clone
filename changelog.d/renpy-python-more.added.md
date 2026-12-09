- **Ren'Py** Python subset: class instances are written to save slots and
  survive rollback (which now keeps deep copies, so later mutation leaves
  the snapshot alone); `str.format`, `%` formatting, f-strings, `[a:b:step]`
  slices, more str/list/dict methods and `divmod chr ord hex oct bin repr`;
  `del`, `assert`, `nonlocal`, `with` over `__enter__`/`__exit__` classes,
  one-line bodies and `;`; class dunder methods, property setters and
  `e.args` on caught exceptions; `[var:spec]` formats in dialogue.
