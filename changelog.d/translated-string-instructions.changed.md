- **Translating DLLs ahead of time** (`tools/dynrpg-emu/translate.rb`) covers the string instructions (`rep movs`, `stos`,
  `scas`, `cmps`) and exchanges with memory, no longer stops at a DLL whose code ends in the middle of an instruction,
  and handles several DLLs at once.
