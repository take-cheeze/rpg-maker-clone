- Ruby runtime: a module included in a subclass of `Array`, `String` or `Hash` overrides the built-in methods, and
  `remove_const` really removes a class, so defining it again makes a new one.
