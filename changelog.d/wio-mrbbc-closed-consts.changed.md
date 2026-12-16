- **Wio (mrbbc) resolves its constants when lowering** (`--closed-consts`): an
  Integer, nil, true or false constant is inlined, a class or any other
  single-assignment constant is one global its definition writes, and the
  constant cache is 4 entries for the 113 reads that stay lookups. The map
  scenarios run 29-33% fewer instructions than with the 128-entry cache
  (1-2% fewer than with slots); static RAM +0.2 KB, internal flash -2.4 KB.
  The hot-constant list is gone.
