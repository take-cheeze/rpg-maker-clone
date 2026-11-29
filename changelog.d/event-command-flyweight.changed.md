- **Wio: an `LCF::EventCommand` reads its fields from its list's bytes.** A
  command is an `LCF::EventList` and an index; `#code`, `#indent`, `#string`
  and `#parameters` are decoded on each read, and `#param` / `#param_count`
  read one parameter or the count without building an Array. The commands a
  looping list keeps (`EventList#command`) no longer hold an Array each.
  `LCF::EventCommand.build` makes a command of its own.
