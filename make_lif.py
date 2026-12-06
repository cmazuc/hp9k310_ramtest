#!/usr/bin/env python3
# Builds a LIF boot image: volume header, one-entry directory, then the code
# preceded by its load address and length.
import struct, sys, time

if len(sys.argv) != 4:
    sys.exit(f"Usage: {sys.argv[0]} <input.bin> <output> <loadaddr>")

code = open(sys.argv[1], "rb").read()
LOAD = int(sys.argv[3], 0)
NAME = b"SYS_RTEST"                      # must be SYS_ + up to 5 chars

SECT = 256
payload = struct.pack(">II", LOAD, len(code)) + code    # struct load {addr,count}
nsec = (len(payload) + SECT - 1) // SECT
FILE_SECTOR = 32                                          # byte 8192
image = bytearray((FILE_SECTOR + nsec) * SECT)

# Volume header (sector 0)
struct.pack_into(">H", image, 0, 0x8000)                  # vol_id
image[2:8] = b"RAMTST"                                    # vol_label
struct.pack_into(">I", image, 8, 2)                       # vol_addr: directory at sector 2
struct.pack_into(">H", image, 12, 4096)                   # vol_oct
struct.pack_into(">I", image, 16, 1)                      # vol_dirsize (sectors)
struct.pack_into(">H", image, 20, 1)                      # vol_version
struct.pack_into(">I", image, 32, FILE_SECTOR + nsec)     # vol_length

def bcd(n): return ((n // 10) << 4) | (n % 10)
t = time.localtime()
toc = bytes(bcd(x) for x in (t.tm_mon, t.tm_mday, t.tm_year % 100,
                             t.tm_hour, t.tm_min, t.tm_sec))

def dirent(name, typ, addr, length, toc, flag, exec_):
    return struct.pack(">10sHII6sHI", name, typ, addr, length, toc, flag, exec_)

dir_off = 2 * SECT
image[dir_off:dir_off+32] = dirent(NAME.ljust(10, b"\0"), 0xE942,
                                   FILE_SECTOR, nsec, toc, 0x8001, LOAD)
unused = dirent(b" " * 10, 0xFFFF, 0, 0, b"\0" * 6, 0x00FF, 0)
for i in range(1, 8):
    image[dir_off + 32*i : dir_off + 32*(i+1)] = unused

image[FILE_SECTOR*SECT : FILE_SECTOR*SECT + len(payload)] = payload
open(sys.argv[2], "wb").write(image)
print(f"{sys.argv[2]}: {len(image)} bytes, load=0x{LOAD:08X}, code={len(code)} bytes")
