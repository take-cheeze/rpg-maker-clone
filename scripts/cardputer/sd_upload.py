#!/usr/bin/env python3
"""Writes the microSD card of a Cardputer or M5Stack Core over its USB cable (cardputer_upload.cxx). Needs pyserial.

  sd_upload.py PORT info            what is on the card
  sd_upload.py PORT format          FAT32, erasing everything
  sd_upload.py PORT put GAME_DIR [EXTRA_FILE...]
                                    into /rpg2k; sounds, movies and Windows binaries are left out,
                                    files already there are skipped
"""

import pathlib
import sys
import time
import zlib

import serial

CHUNK = 4096
FAST = 921600
SKIP_DIRS = {"sound", "movie"}  # the firmware decodes neither
SKIP_SUFFIXES = {".exe", ".dll"}


class Board:
    def __init__(self, path):
        self.port = serial.Serial()
        self.port.port = path
        self.port.baudrate = 115200
        self.port.timeout = 0.2
        self.port.dtr = self.port.rts = False
        self.port.open()
        self.port.rts = True  # reset into the app
        time.sleep(0.2)
        self.port.rts = False
        end = time.time() + 15
        while time.time() < end:
            self.port.write(b"UPL?\n")
            if self.port.readline().strip() == b"> ready":
                break
        else:
            sys.exit("the board did not answer; is this firmware on it?")
        time.sleep(0.3)
        self.port.reset_input_buffer()
        self.port.timeout = 120
        self.command(f"B {FAST}")
        time.sleep(0.1)
        self.port.baudrate = FAST
        time.sleep(0.1)

    def reply(self):
        while True:
            line = self.port.readline()
            if not line:
                sys.exit("the board stopped answering")
            if line.startswith(b"> "):
                return line[2:].decode("utf-8", "replace").strip()

    def command(self, text):
        self.port.write(text.encode() + b"\n")
        return self.reply()

    def put(self, data, rel):
        want = f"{zlib.crc32(data):08x}"
        if self.command(f"S {rel}") == f"{len(data)} {want}":
            return False
        answer = self.command(f"P {len(data)} {rel}")
        if answer != "go":
            sys.exit(f"{rel}: {answer}")
        for at in range(0, len(data), CHUNK):
            self.port.write(data[at : at + CHUNK])
            if (answer := self.reply()) != "K":
                sys.exit(f"{rel}: {answer}")
        answer = self.reply()
        if answer != f"ok {want}":
            sys.exit(f"{rel}: {answer}")
        return True


def main():
    if len(sys.argv) < 3 or sys.argv[2] not in ("info", "format", "put"):
        sys.exit(__doc__)
    path, verb, rest = sys.argv[1], sys.argv[2], sys.argv[3:]
    board = Board(path)
    if verb in ("info", "format"):
        print(board.command("I" if verb == "info" else "F"))
    else:
        game = pathlib.Path(rest[0])
        files = [
            (p, p.relative_to(game).as_posix())
            for p in sorted(game.rglob("*"))
            if p.is_file()
            and p.relative_to(game).parts[0].lower() not in SKIP_DIRS
            and p.suffix.lower() not in SKIP_SUFFIXES
        ]
        files += [(pathlib.Path(f), pathlib.Path(f).name) for f in rest[1:]]
        total = sum(p.stat().st_size for p, _ in files)
        done, start = 0, time.time()
        for i, (source, rel) in enumerate(files):
            data = source.read_bytes()
            sent = board.put(data, f"rpg2k/{rel}")
            done += len(data)
            if i % 25 == 0 or i == len(files) - 1:
                print(f"{i + 1}/{len(files)} files, {done * 100 // max(total, 1)}%, {time.time() - start:.0f}s", flush=True)
    board.port.write(b"Q\n")


if __name__ == "__main__":
    main()
