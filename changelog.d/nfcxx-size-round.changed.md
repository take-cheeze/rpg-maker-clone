- `3rd/nfcxx` moves to nfcxx `main` (3c527c2d): bc2cpp drops more runtime checks and shares more code in the generated engine
  (strict arity, fiber-free plain code, root-context-only calls, outlined and shared ivar writers, trusted declared types,
  proven inline receivers, ivar slots that start as nil, bounded fixnum loops), which shrinks the Wio firmware.
