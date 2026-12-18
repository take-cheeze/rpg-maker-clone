#!/usr/bin/env python3
"""Pack a base-0, -Wl,-q linked ELF into the nano7-untethered loader's .hbapp.

Format (read by the loader's hb_reloc.c):
  header  <IIIIII: magic 'HRL1', entry offset, image size, span size,
          reloc count, alignment
  image   every PROGBITS section at its VMA from 0 (gaps zeroed; NOBITS is
          zeroed by the loader up to the span)
  relocs  u32 image offsets the loader adds the load base to

The loader rebases 32-bit words only. Unlike the SDK's mkrelocapp.py this also
rebases R_ARM_TARGET1, which is how GCC writes .init_array entries: dropping
them leaves every C++ static constructor pointing at address 0.

Usage: pack_hbapp.py IN.elf OUT.hbapp [ENTRY_SYMBOL]
"""
import struct
import sys

from elftools.elf.constants import SH_FLAGS
from elftools.elf.elffile import ELFFile
from elftools.elf.relocation import RelocationSection
from elftools.elf.sections import SymbolTableSection

MAGIC = 0x314C5248  # 'HRL1'
ALIGN = 16
REBASED = {2: "R_ARM_ABS32", 38: "R_ARM_TARGET1"}
# Position-independent within the image: nothing to do at load.
RELATIVE = {
    0: "R_ARM_NONE", 3: "R_ARM_REL32", 10: "R_ARM_THM_CALL", 11: "R_ARM_THM_PC8",
    28: "R_ARM_CALL", 29: "R_ARM_JUMP24", 30: "R_ARM_THM_JUMP24", 40: "R_ARM_V4BX",
    41: "R_ARM_TARGET2",  # the Makefile links with --target2=rel
    42: "R_ARM_PREL31", 51: "R_ARM_THM_JUMP19", 54: "R_ARM_THM_PC12",
    102: "R_ARM_THM_JUMP11", 103: "R_ARM_THM_JUMP8",
}
# Linker-made interworking stubs carry an absolute target word with no
# relocation of its own (see mkrelocapp.py's step 4).
STUB_SUFFIXES = ("_from_arm", "_from_thumb", "_veneer", "_change_to_arm")
LDR_PC_PC_M4 = 0xE51FF004


def fail(msg):
    sys.exit(f"pack_hbapp: error: {msg}")


def main(in_path, out_path, entry_sym="payload_entry"):
    with open(in_path, "rb") as f:
        elf = ELFFile(f)
        entry = None
        undef = set()
        stubs = set()
        for sec in elf.iter_sections():
            if not isinstance(sec, SymbolTableSection):
                continue
            for sym in sec.iter_symbols():
                if sym.name == entry_sym and sym["st_info"]["type"] == "STT_FUNC":
                    entry = sym["st_value"] & ~1
                if sym["st_shndx"] == "SHN_UNDEF" and sym.name and sym["st_info"]["bind"] != "STB_WEAK":
                    undef.add(sym.name)
                if sym.name.endswith(STUB_SUFFIXES):
                    stubs.add((sym["st_value"] & ~1, sym.name))
        if undef:
            fail(f"undefined symbols: {sorted(undef)[:12]}")
        if entry is None:
            fail(f"entry symbol {entry_sym} not found")

        alloc = [s for s in elf.iter_sections() if s["sh_flags"] & SH_FLAGS.SHF_ALLOC and s["sh_size"]]
        if min(s["sh_addr"] for s in alloc) != 0:
            fail("lowest section VMA is not 0 (link with -Ttext,0)")
        span = max(s["sh_addr"] + s["sh_size"] for s in alloc)
        progbits = [s for s in alloc if s["sh_type"] != "SHT_NOBITS"]
        image_end = max(s["sh_addr"] + s["sh_size"] for s in progbits)
        image = bytearray(image_end)
        for s in progbits:
            image[s["sh_addr"]:s["sh_addr"] + s["sh_size"]] = s.data()

        offs = []
        for sec in elf.iter_sections():
            if not isinstance(sec, RelocationSection):
                continue
            target = elf.get_section(sec["sh_info"])
            if not target["sh_flags"] & SH_FLAGS.SHF_ALLOC:
                continue
            symtab = elf.get_section(sec["sh_link"])
            for r in sec.iter_relocations():
                kind = r["r_info_type"]
                if kind in REBASED:
                    sym = symtab.get_symbol(r["r_info_sym"])
                    if sym["st_shndx"] == "SHN_ABS":
                        continue
                    offs.append(r["r_offset"])
                elif kind not in RELATIVE:
                    sym = symtab.get_symbol(r["r_info_sym"])
                    fail(f"relocation type {kind} at {r['r_offset']:#x} in {target.name} "
                         f"({sym.name or 'section'}) cannot be rebased: build with "
                         f"-mword-relocations and without thread_local")

        for addr, name in sorted(stubs):
            words = [struct.unpack_from("<I", image, addr + 4 * i)[0]
                     for i in range(4) if addr + 4 * i + 4 <= image_end]
            # bx pc; b .-2; b TARGET: PC-relative, nothing to rebase.
            if words and words[0] & 0xffff == 0x4778 and len(words) > 1 and words[1] >> 24 == 0xea:
                continue
            if LDR_PC_PC_M4 not in words:
                fail(f"linker stub {name} at {addr:#x} has an unknown form")
            offs.append(addr + 4 * (words.index(LDR_PC_PC_M4) + 1))

        offs = sorted(set(offs))
        if offs and offs[-1] + 4 > image_end:
            fail(f"relocation at {offs[-1]:#x} is outside the image")

    with open(out_path, "wb") as out:
        out.write(struct.pack("<IIIIII", MAGIC, entry, image_end, span, len(offs), ALIGN))
        out.write(image)
        out.write(b"".join(struct.pack("<I", o) for o in offs))
    print(f"wrote {out_path}: entry={entry:#x} image={image_end} span={span} "
          f"bss={span - image_end} relocs={len(offs)}")


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__)
    main(*sys.argv[1:])
