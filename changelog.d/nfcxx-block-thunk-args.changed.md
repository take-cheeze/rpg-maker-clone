- **bc2cpp** A yield from native code to a compiled block (`Array#sort`'s
  comparator, a native's `each`) no longer copies its arguments into a new
  Array (take-cheeze/nfcxx#1865): about 2,500 fewer objects when the Wio
  Terminal loads Nepheshel's map 355.
