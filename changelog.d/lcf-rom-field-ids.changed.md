- **RPG2000/2003** A compiled build finds an LCF record's field by name in
  the schema's constant tables (`LCF.rom_field_id`) instead of building a
  name-to-chunk-id Hash for each record type on the heap (about 5 KB on a
  Nepheshel map on the Wio Terminal).
