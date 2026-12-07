#!/usr/bin/env python3
# Generates scripts/renpy/fixtures/rpa/game/data.rpa, the committed RPA-3.0
# fixture scripts/renpy/testbed_check.rb reads. Written with Python's own
# pickle/zlib -- the reference encoder for the format -- so the fixture is a
# genuine archive, not bytes this repo invented. Run:
#   python3 scripts/renpy/gen_rpa_fixture.py

import os
import pickle
import zlib

ROOT = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(ROOT, "fixtures", "rpa", "game", "data.rpa")

MEMBERS = {
    "game/script.rpy": b'label start:\n    "from the archive"\n',
    "game/images/bg.png": bytes(range(64)),
}
KEY = 0x4242424242424242
HEADER_LEN = 42  # "RPA-3.0 %016x %016x\n"


def main():
    data = bytearray()
    index = {}
    for name, blob in MEMBERS.items():
        index[name] = [(HEADER_LEN + len(data), len(blob), b"")]
        data += blob
    packed = zlib.compress(pickle.dumps(index, protocol=4))
    header = ("RPA-3.0 %016x %016x\n" % (HEADER_LEN + len(data), KEY)).encode()
    assert len(header) == HEADER_LEN
    body = bytes(b ^ (KEY & 0xFF) for b in data)
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "wb") as f:
        f.write(header + body + packed)
    print("wrote", OUT, os.path.getsize(OUT), "bytes")


if __name__ == "__main__":
    main()
