- The mrbbc runtime follows CRuby in more places (nfcxx bump): `round`, `floor` and `ceil` to negative digits, instance
  variables and methods looked up by a name made at run time, argument counts of lambdas with keywords, and a blockless
  `each` or `map` that is returned or passed on is an Enumerator.
