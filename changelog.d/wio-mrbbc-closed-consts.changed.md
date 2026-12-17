- **Wio (mrbbc) resolves its constants when lowering** (`--closed-consts`): an
  Integer, nil, true or false constant is inlined, a class or any other
  single-assignment constant is one global its definition writes, core and
  host constants (`scripts/wio/closed_native.txt`, `closed_host.txt`) are read
  once at the start, and the constant cache is 4 entries for the 8 reads that
  stay lookups. The map scenarios run 29-33% fewer instructions than with the
  128-entry cache; static RAM +0.3 KB, internal flash -2.5 KB. The
  hot-constant list is gone.
