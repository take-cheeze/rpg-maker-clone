"""Download a file from a Wio Terminal's microSD card over USB-CDC serial.

Needs the card loader (app/wio/src/sd_upload_main.cxx), which answers GET:
  python3 scripts/wio/sd_get.py /rpg2k/shot_300.bmp OUT_PATH
"""
import argparse
import sys
import time

import serial


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("remote")
    ap.add_argument("local")
    ap.add_argument("--port", default="/dev/ttyACM0")
    ap.add_argument("--baud", type=int, default=115200)
    args = ap.parse_args()
    with serial.Serial(args.port, args.baud, timeout=10) as ser:
        time.sleep(0.5)
        ser.reset_input_buffer()
        ser.write(("GET " + args.remote + "\n").encode("utf-8"))
        head = ser.readline().decode("utf-8", "replace").strip()
        if not head.startswith("OK "):
            sys.exit("card loader: " + head)
        size = int(head[3:])
        data = bytearray()
        while len(data) < size:
            part = ser.read(size - len(data))
            if not part:
                sys.exit("timed out after %d of %d bytes" % (len(data), size))
            data.extend(part)
    with open(args.local, "wb") as f:
        f.write(data)
    print("saved %d bytes to %s" % (size, args.local))


if __name__ == "__main__":
    main()
