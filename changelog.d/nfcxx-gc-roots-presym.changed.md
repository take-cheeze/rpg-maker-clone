- bc2cpp roots fewer values on the GC arena: a direct call's arena exit takes its result first, register flow follows
  inlined-block end labels, and a value held across a literal-keyed Hash literal or a literal `===` stays unrooted. The
  Wio firmware is about 3.8 KB smaller. The mrbbc symbol table gains `row_int`.
