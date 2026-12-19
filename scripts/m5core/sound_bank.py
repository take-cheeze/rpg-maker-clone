#!/usr/bin/env python3
"""Converts a General MIDI SoundFont into the M5Stack firmware's sound bank (app/m5core/src/midi_synth.h).

  sound_bank.py SOUNDFONT.sf2 bank.bin

One velocity layer per key, 16-bit mono samples, a volume envelope; no filters, LFOs or reverb.
"""

import array
import struct
import sys

VELOCITY = 100
DRUMS = 128  # the bank's preset after the 128 melodic programs
REGION = struct.Struct("<4I4BhH3HHHBBHH")  # midi_synth.cxx's Region, 40 bytes


def chunks(data, start, end):
    at = start
    while at + 8 <= end:
        tag, size = data[at : at + 4], struct.unpack_from("<I", data, at + 4)[0]
        yield tag, at + 8, size
        at += 8 + size + (size & 1)


def signed(v):
    return v - 0x10000 if v & 0x8000 else v


def load(path):
    data = open(path, "rb").read()
    if data[:4] != b"RIFF" or data[8:12] != b"sfbk":
        sys.exit(f"{path}: not a SoundFont")
    found = {}
    for tag, at, size in chunks(data, 12, len(data)):
        if tag == b"LIST":
            for sub, sat, ssize in chunks(data, at + 4, at + size):
                found[sub.decode()] = data[sat : sat + ssize]
    return found


def records(blob, fmt):
    return [struct.unpack_from(fmt, blob, i) for i in range(0, len(blob), struct.calcsize(fmt))]


def zones(bags, gens, first, last, final):
    """The zones bags[first:last] as generator dicts, the global one folded into the rest."""
    out, common = [], {}
    for i in range(first, last):
        zone = {op: amount for op, amount in gens[bags[i][0] : bags[i + 1][0]]}
        if final in zone:
            out.append({**common, **zone})
        elif i == first:
            common = zone
    return out


def covers(zone, op, value):
    r = zone.get(op, 127 << 8)
    return (r & 0xFF) <= value <= (r >> 8)


def seconds(timecents):
    return 2 ** (signed(timecents) / 1200)


def ms(value):
    return max(0, min(0xFFFF, round(value * 1000)))


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    sf = load(sys.argv[1])
    phdr, pbag, pgen = records(sf["phdr"], "<20sHHHIII"), records(sf["pbag"], "<HH"), records(sf["pgen"], "<HH")
    inst, ibag, igen = records(sf["inst"], "<20sH"), records(sf["ibag"], "<HH"), records(sf["igen"], "<HH")
    shdr = records(sf["shdr"], "<20sIIIIIBbHH")
    smpl = sf["smpl"]

    samples = array.array("h")
    placed = {}  # (first, last) in the font -> offset in the bank
    presets = []
    regions = []

    by_number = {(p[2], p[1]): (i, p) for i, p in enumerate(phdr[:-1])}
    for number in range(129):
        key = (128, 0) if number == DRUMS else (0, number)
        first = len(regions)
        if key in by_number:
            i, p = by_number[key]
            for pz in zones(pbag, pgen, p[3], phdr[i + 1][3], 41):
                if not covers(pz, 44, VELOCITY):
                    continue
                n = pz[41]
                for iz in zones(ibag, igen, inst[n][1], inst[n + 1][1], 53):
                    if not covers(iz, 44, VELOCITY):
                        continue
                    pr, ir = pz.get(43, 127 << 8), iz.get(43, 127 << 8)
                    lo, hi = max(pr & 0xFF, ir & 0xFF), min(pr >> 8, ir >> 8)
                    if lo > hi:
                        continue
                    # A preset zone's generators add to the instrument's.
                    def gen(op, default=0):
                        return signed(iz.get(op, default & 0xFFFF)) + signed(pz.get(op, 0))

                    s = shdr[iz[53]]
                    start = s[1] + signed(iz.get(0, 0)) + 32768 * signed(iz.get(4, 0))
                    end = s[2] + signed(iz.get(1, 0)) + 32768 * signed(iz.get(12, 0))
                    loop0 = s[3] + signed(iz.get(2, 0)) + 32768 * signed(iz.get(45, 0))
                    loop1 = s[4] + signed(iz.get(3, 0)) + 32768 * signed(iz.get(50, 0))
                    if end <= start:
                        continue
                    if (start, end) not in placed:
                        placed[start, end] = len(samples)
                        samples.frombytes(smpl[start * 2 : end * 2])
                        samples.extend([0] * 4)
                    at = placed[start, end]
                    mode = iz.get(54, 0) & 3
                    looped = mode in (1, 3) and start <= loop0 < loop1 <= end
                    root = iz.get(58, 0xFFFF)
                    root = root if root < 128 else s[6]
                    tune = gen(51) * 100 + gen(52) + s[7]
                    hold = seconds(iz.get(35, 0x8000 | 20768)) if 35 in iz else 0
                    decay = seconds(gen(36, -12000) & 0xFFFF)
                    sustain_cb = max(0, min(1440, gen(37)))
                    # Font attenuations are applied at 0.4 of their value, as the common players do.
                    gain_cb = max(0, gen(48)) * 0.4
                    regions.append(
                        REGION.pack(
                            at,
                            at + (end - start),
                            at + (loop0 - start) if looped else 0,
                            at + (loop1 - start) if looped else 0,
                            lo,
                            hi,
                            root if root < 128 else 60,
                            (1 if looped else 0) | (2 if mode == 3 else 0),
                            max(-32768, min(32767, tune)),
                            min(0xFFFF, s[5]),
                            ms(seconds(gen(34, -12000) & 0xFFFF)),
                            ms(decay),
                            ms(seconds(gen(38, -12000) & 0xFFFF)),
                            round(32767 * 10 ** (-sustain_cb / 200)),
                            round(32767 * 10 ** (-gain_cb / 200)),
                            min(100, max(0, gen(56, 100))),
                            iz.get(57, 0) & 0xFF,
                            ms(hold),
                            0,
                        )
                    )
        presets.append((first, len(regions) - first))

    # Header, preset table, regions, then the samples from a 4-byte boundary.
    table = b"".join(struct.pack("<HH", *p) for p in presets)
    samples_at = (16 + len(table) + REGION.size * len(regions) + 3) // 4 * 4
    head = struct.pack("<8sII", b"SNDBANK1", len(regions), samples_at)
    blob = head + table + b"".join(regions)
    blob += b"\0" * (samples_at - len(blob)) + samples.tobytes()
    open(sys.argv[2], "wb").write(blob)
    missing = [n for n, (_, count) in enumerate(presets) if not count]
    print(f"sound_bank: {len(regions)} regions, {len(blob)} bytes; programs without a sound: {missing}")


if __name__ == "__main__":
    main()
