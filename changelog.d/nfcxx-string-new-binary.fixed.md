- **mrbbc:** the LCF codec's byte buffers no longer raise
  `Encoding::CompatibilityError` when a CP932 string is appended to them.
  nfcxx's `String.new` now returns a BINARY string, as CRuby's does.
