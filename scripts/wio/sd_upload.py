#!/usr/bin/env python3
"""Push files onto a Wio Terminal's microSD card over USB-CDC serial.

Talks to the `wio_sd_upload` PlatformIO environment
(app/wio/src/sd_upload_main.cxx), a throwaway firmware whose only job is to
receive files over Serial and write them to SD -- for a dev machine with a
board but no card reader to pull the card into. Flash that environment first
(`pio run -e wio_sd_upload -t upload`), run this, then reflash whichever real
firmware (`wio`) you actually want running.

Usage:
    scripts/wio/sd_upload.py [--port /dev/ttyACM0] LOCAL:REMOTE [LOCAL:REMOTE ...]

LOCAL is a file or a directory; a directory is copied whole, its contents
going under REMOTE. Names may be Japanese (UTF-8). Missing directories on the
card are made.

Example (a game for the `wio` firmware):
    scripts/wio/sd_upload.py GAME_DIR:/rpg2k .pio/build/wio/firmware_qspi.bin:/qspi.bin
"""

import argparse
import os
import sys
import time

import serial


CHUNK = 4096  # the loader's receive buffer (sd_upload_main.cxx)


def read_line(ser):
    line = ser.readline()
    if not line.endswith(b"\n"):
        raise RuntimeError(f"timed out waiting for a reply, got {line!r}")
    return line.decode("utf-8", "replace").strip()


def put_file(ser, local_path, remote_path):
    with open(local_path, "rb") as f:
        data = f.read()

    ser.write(f"PUT {len(data)} {remote_path}\n".encode("utf-8"))
    reply = read_line(ser)
    if reply != "OK":
        raise RuntimeError(f"PUT {remote_path} rejected: {reply}")

    # one chunk at a time, each acknowledged: the board's receive buffer is
    # small and the card can stall for seconds
    off = 0
    while off < len(data):
        n = min(CHUNK, len(data) - off)
        # a short transfer ending on a 64-byte USB packet boundary can stall
        # on the board; the loader expects it one byte short (sd_upload_main.cxx)
        if n < CHUNK and n % 64 == 0:
            n -= 1
        ser.write(data[off : off + n])
        reply = read_line(ser)
        if reply != "+":
            raise RuntimeError(f"PUT {remote_path} failed at byte {off}: {reply}")
        off += n

    reply = read_line(ser)
    if not reply.startswith("DONE"):
        raise RuntimeError(f"PUT {remote_path} failed: {reply}")
    written = int(reply.split()[1])
    if written != len(data):
        raise RuntimeError(f"PUT {remote_path}: wrote {written} of {len(data)} bytes")
    return written


def expand(local, remote):
    """(local file, remote path) pairs; a directory yields every file under it."""
    if not os.path.isdir(local):
        return [(local, remote)]
    pairs = []
    for dirpath, dirnames, filenames in os.walk(local):
        dirnames.sort()
        rel = os.path.relpath(dirpath, local)
        base = remote.rstrip("/") if rel == "." else f"{remote.rstrip('/')}/{rel}"
        pairs += [(os.path.join(dirpath, n), f"{base}/{n}") for n in sorted(filenames)]
    return pairs


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", default="/dev/ttyACM0")
    parser.add_argument("--baud", type=int, default=115200)
    parser.add_argument("files", nargs="+", metavar="LOCAL:REMOTE", help="e.g. GAME_DIR:/rpg2k")
    args = parser.parse_args()

    pairs = []
    for spec in args.files:
        local, sep, remote = spec.rpartition(":")
        if not sep or not local or not remote.startswith("/"):
            parser.error(f"expected LOCAL:/REMOTE, got {spec!r}")
        if not os.path.exists(local):
            parser.error(f"no such file or directory: {local}")
        pairs += expand(local, remote)

    total = sum(os.path.getsize(local) for local, _ in pairs)
    with serial.Serial(args.port, args.baud, timeout=60) as ser:
        # end any half-sent command a failed run left behind, then drop its replies
        ser.write(b"\n")
        time.sleep(0.3)
        ser.reset_input_buffer()
        ser.write(b"PING\n")
        reply = read_line(ser)
        if reply != "PONG SD_OK":
            sys.exit(f"board did not report a usable SD card: {reply!r}")

        done = 0
        start = time.monotonic()
        for i, (local, remote) in enumerate(pairs, 1):
            done += put_file(ser, local, remote)
            rate = done / max(time.monotonic() - start, 1e-3) / 1024
            print(f"[{i}/{len(pairs)}] {done * 100 // max(total, 1)}% {rate:.0f} KB/s  {remote}", flush=True)


if __name__ == "__main__":
    main()
