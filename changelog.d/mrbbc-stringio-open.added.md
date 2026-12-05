- The mrbbc engine bridge runs StringIO's unchanged Ruby `open` implementation,
  checking cleanup after normal completion, exceptions and nonlocal returns.
