- Fixed SAVE_SYSTEM field 75 (`current_bgm`) being omitted when no BGM was
  current: genuine saves always carry it, "(OFF)" when idle, like fields
  76–78. The rest of fields 71–140 was audited against genuine saves in
  the same pass; field 33 at zero variables remains open.
