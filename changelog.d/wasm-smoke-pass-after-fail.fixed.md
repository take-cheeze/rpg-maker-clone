- **CI wasm browser smokes** no longer print a `PASS` verdict or schedule a
  successful exit after a zip fails its `--expect`, `--reject`, or
  minimum-frame checks; the success path now runs only when the smoke passed.
