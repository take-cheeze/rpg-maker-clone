- **KiriKiri2/XP3**: add the host-side, dependency-free foundation for reading
  common unencrypted KiriKiri/KAG XP3 archives and decoding Japanese scenario
  text (`scripts/xp3/xp3_archive.rb`): validate the `XP3\r\n` magic while
  tolerating reserved-header/version variance via the index-offset pointer,
  parse the index and `File`/`info`/`segm` chunks, inflate zlib index and
  segments (standard zlib with a raw-deflate fallback), concatenate
  multi-segment files, list entries and return bytes from `read`/`each_file`,
  and decode UTF-16LE plus cp932/Windows-31J entry names and `.ks`/`.tjs`
  scenario bytes to UTF-8. Encrypted/obfuscated indices and segments are
  reported as a narrow structured `KrkrXp3::UnsupportedEncryption` error with no
  key guessing or decryption claim; a synthetic in-check round-trip
  (`scripts/xp3/testbed_check.rb`, no real game data) covers the archive,
  cp932 names/content, bad-magic/truncated input and the encrypted-index
  residual. Real commercial/encrypted XP3 compatibility and on-target
  mruby/wasm cp932 decode via the vendored unicode-mappings tables remain
  residual.
