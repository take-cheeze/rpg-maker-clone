#!/usr/bin/env python3
"""Splice a V99 payload into your own card's CHESS game image.

Usage: pack.py STOCK_code_CHESS.bin.dfxz PAYLOAD.bin OUTPUT.dfxz
A .dfxz is a little-endian CRC-16/KERMIT of the image, then the image as xz.
"""
import hashlib
import lzma
import struct
import sys

STOCK_SHA256 = "ed36acb20f5b0de8d2baf795b1f2bf8fcd0c39071fc763290cfed53343dc7c90"
LOAD_AT = 0x30000  # v99.ld
TRAMPOLINE_AT, TRAMPOLINE = 0x200, bytes.fromhex("23ea03380c78")  # jmp 0x38030000
FRAME_AT, FRAME_BRANCH = 0x9490, bytes.fromhex("00e8b8b6")  # br 0x200


def crc16(data):
    k = 0
    for b in data:
        k ^= b
        for _ in range(8):
            k = (k >> 1) ^ 0x8408 if k & 1 else k >> 1
    return k


def main(stock, payload, output):
    with open(stock, "rb") as f:
        image = bytearray(lzma.decompress(f.read()[2:]))
    if hashlib.sha256(image).hexdigest() != STOCK_SHA256:
        sys.exit(f"{stock}: not the stock CHESS image this port was written for")
    with open(payload, "rb") as f:
        blob = f.read()
    image[TRAMPOLINE_AT : TRAMPOLINE_AT + len(TRAMPOLINE)] = TRAMPOLINE
    image[FRAME_AT : FRAME_AT + len(FRAME_BRANCH)] = FRAME_BRANCH
    image += bytes(LOAD_AT - len(image)) + blob
    xz = lzma.compress(
        bytes(image),
        format=lzma.FORMAT_XZ,
        check=lzma.CHECK_CRC64,
        filters=[{"id": lzma.FILTER_LZMA2, "preset": 0, "dict_size": 32768}],
    )
    with open(output, "wb") as f:
        f.write(struct.pack("<H", crc16(image)) + xz)


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
