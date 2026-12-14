- **RPG2k map loading** now reads a map's bytes where the platform already
  holds them (`LCF.mapped_file`) before opening the file, so a mapped map
  needs no heap copy of the whole `.lmu` on the Wio mrbbc build; unmapped
  paths still stream from `File.open`.
