- Ruby runtime (nfcxx bump): more of CRuby's core methods, `Enumerable` for the program's own classes, CRuby's error messages,
  and programs that were refused to compile now run (a `super` in a `define_method` body, a `super` from a subclass of `Array`
  or `Hash`).
- The Wio firmware is smaller: integer arithmetic is inlined only in the methods of `app/wio/mrbbc_hot.txt`, and a
  `NoMethodError` for a private or protected method shows `<sym>` in place of its name.
