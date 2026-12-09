- **bc2cpp checks of this repository's world moved here from nfcxx**: the closed-build guards
  (`frames_only`, `frame_free_raise`, `rom_method_tables`, `vm_bytecode_free`, `vm_free_inventory`,
  `vm_unreachable`, `cross_unit_row`, `class_body_left_ops`), the engine reports (`refusal_census`,
  `self_send_census`, `declarations_duplicates`) and the mrbbc census of the closed world are in
  `scripts/bc2cpp-rpg/`; `bc2cpp-build` now runs the census. `scripts/ci/check_registry.rb` no longer reads
  nfcxx's `checks.list`, so a check nfcxx adds needs no policy entry here.
