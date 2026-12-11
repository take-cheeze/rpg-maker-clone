- The mrbbc runtime's default pool drops the object list link from each object's header (an 8-byte header, and the sweep walks
  the pool's chunks), so a pooled object is 8 bytes smaller. Lowered programs and the RPG2000/2003 engine's boot check are
  unchanged. `3rd/nfcxx` moves to nfcxx `0ae4035`.
