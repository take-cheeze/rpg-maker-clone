- The Wio firmware leaves out a few more unused core methods (`String#succ!`,
  `String#strip!`, `Hash#default=`, ...): the closed build's core proof keeps
  a suffixed name only when its base was read as text.
