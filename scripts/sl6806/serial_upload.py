#!/usr/bin/env python3
"""Uploads the SL6806 game firmware over the running game's USB serial port: no power cycle.

    scripts/sl6806/serial_upload.py [APP_BUILD_DIR, default ./build-sl6806/app] [--log SECONDS]

The game (app/sl6806/src/sl6806_update.cxx) takes the payload, then only the 4 KiB sectors of xip.bin + game.bin that
differ are erased, written and read back, and it restarts into the new firmware. --log copies the new firmware's log
to stdout for that long. The first install still goes through scripts/sl6806/upload.bash in bootloader mode.
"""

import glob
import os
import select
import struct
import sys
import termios
import time
import tty
import zlib

BASE = 0x10000
LIMIT = 0x3F9000
SECTOR = 0x1000
CHUNK = 0x1000
STATUS = {1: "address out of range", 2: "CRC mismatch", 3: "read back differs", 4: "no payload",
          5: "timed out", 6: "unknown ROM flash driver", 7: "the flash is already half-written"}


def find_port(wait):
    end = time.time() + wait
    while True:
        for tty_dir in glob.glob("/sys/class/tty/ttyACM*"):
            usb = os.path.realpath(os.path.join(tty_dir, "device", ".."))
            try:
                ids = [open(os.path.join(usb, f)).read().strip() for f in ("idVendor", "idProduct")]
            except OSError:
                continue
            if ids == ["1209", "0001"]:
                return "/dev/" + os.path.basename(tty_dir)
        if time.time() > end:
            sys.exit("error: no SL6806 serial port (1209:0001); is the game running? "
                     "The first install needs scripts/sl6806/upload.bash")
        time.sleep(0.2)


class Port:
    def __init__(self, path):
        self.fd = os.open(path, os.O_RDWR | os.O_NOCTTY)
        tty.setraw(self.fd)
        attrs = termios.tcgetattr(self.fd)
        attrs[2] |= termios.CLOCAL
        termios.tcsetattr(self.fd, termios.TCSANOW, attrs)
        termios.tcflush(self.fd, termios.TCIOFLUSH)
        self.pending = b""

    def write(self, data):
        view = memoryview(data)
        while view:
            n = os.write(self.fd, view)
            view = view[n:]

    def read(self, n, timeout):
        end = time.time() + timeout
        while len(self.pending) < n:
            left = end - time.time()
            if left <= 0 or not select.select([self.fd], [], [], left)[0]:
                sys.exit("error: the player stopped answering")
            self.pending += os.read(self.fd, 4096)
        out, self.pending = self.pending[:n], self.pending[n:]
        return out

    def until(self, marker, timeout):
        end = time.time() + timeout
        while marker not in self.pending:
            left = end - time.time()
            if left <= 0 or not select.select([self.fd], [], [], left)[0]:
                sys.exit("error: no %r from the player" % marker)
            self.pending += os.read(self.fd, 4096)
        self.pending = self.pending.split(marker, 1)[1]


def status(port, what, timeout=10):
    s = port.read(1, timeout)[0]
    if s:
        sys.exit("error: %s: %s" % (what, STATUS.get(s, "status %d" % s)))


def main():
    args = sys.argv[1:]
    log = 0
    if "--log" in args:
        i = args.index("--log")
        log = float(args[i + 1])
        del args[i:i + 2]
    app = args[0] if args else os.path.join(os.path.dirname(__file__), "../../build-sl6806/app")
    payload = open(os.path.join(app, "payload.bin"), "rb").read()
    xip = open(os.path.join(app, "xip.bin"), "rb").read()
    game = open(os.path.join(app, "game.bin"), "rb").read()
    pad = lambda b: b + bytes(-len(b) % SECTOR)
    region = pad(pad(xip) + game)  # the layout scripts/sl6806/upload.bash writes
    if len(region) > LIMIT - BASE:
        sys.exit("error: %d bytes is over the %d the flash has" % (len(region), LIMIT - BASE))

    start = time.time()
    port = Port(find_port(5))
    port.write(b"\nsl6806-update\n")
    port.until(b"UPDATE READY\n", 10)

    port.write(b"P" + struct.pack("<I", len(payload)) + payload + struct.pack("<I", zlib.crc32(payload)))
    status(port, "payload")

    sectors = len(region) // SECTOR
    differ = []
    for i in range(sectors):
        port.write(b"C" + struct.pack("<II", BASE + i * SECTOR, SECTOR))
    for i in range(sectors):
        status(port, "reading flash 0x%x" % (BASE + i * SECTOR))
        (crc,) = struct.unpack("<I", port.read(4, 10))
        differ.append(crc != zlib.crc32(region[i * SECTOR:(i + 1) * SECTOR]))
    compared = time.time()

    written = 0
    i = 0
    while i < sectors:
        if not differ[i]:
            i += 1
            continue
        j = i
        while j < sectors and differ[j]:
            j += 1
        addr, size = BASE + i * SECTOR, (j - i) * SECTOR
        port.write(b"E" + struct.pack("<II", addr, size))
        status(port, "erasing 0x%x..0x%x" % (addr, addr + size), 60)
        for off in range(0, size, CHUNK):
            data = region[i * SECTOR + off:i * SECTOR + off + CHUNK]
            port.write(b"W" + struct.pack("<II", addr + off, len(data)) + data + struct.pack("<I", zlib.crc32(data)))
            status(port, "writing 0x%x" % (addr + off))
        written += size
        print("flash 0x%x..0x%x written and verified" % (addr, addr + size))
        i = j

    port.write(b"R")
    status(port, "restart")
    os.close(port.fd)
    print("%d of %d KiB rewritten: compared in %.1f s, done in %.1f s; restarting" %
          (written // 1024, len(region) // 1024, compared - start, time.time() - start))

    if log > 0:
        time.sleep(0.5)  # the old port goes away first
        port = Port(find_port(15))
        end = time.time() + log
        while time.time() < end:
            if select.select([port.fd], [], [], end - time.time())[0]:
                sys.stdout.buffer.write(os.read(port.fd, 4096))
                sys.stdout.flush()


if __name__ == "__main__":
    main()
