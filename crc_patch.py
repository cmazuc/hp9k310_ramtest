#!/usr/bin/env python3
# Writes the CRC-32 (zlib's) of the image's first <offset> bytes into the long
# at <offset>, where the program's img_crc is; the program checks its own copy
# against it at start-up.
import struct
import sys
import zlib

if len(sys.argv) != 3:
    sys.exit("Usage: crc_patch.py <image.bin> <offset>")
path, off = sys.argv[1], int(sys.argv[2], 0)
data = bytearray(open(path, "rb").read())
crc = zlib.crc32(bytes(data[:off])) & 0xFFFFFFFF
data[off:off + 4] = struct.pack(">I", crc)
open(path, "wb").write(data)
print("%s: CRC %08X" % (path, crc))
