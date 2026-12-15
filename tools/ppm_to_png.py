#!/usr/bin/env python3
"""ppm_to_png.py IN.ppm OUT.png [SCALE]: a binary PPM (P6, 8 bits) as a PNG, each pixel SCALE times wide and
high (default 2: Quake's 320x200 as 640x400). The standard library alone (zlib)."""
import struct
import sys
import zlib


def read_ppm(path):
    data = open(path, 'rb').read()
    fields, at = [], 0
    while len(fields) < 4:                     # P6, width, height, the maximum: whitespace apart
        while data[at:at + 1].isspace():
            at += 1
        start = at
        while not data[at:at + 1].isspace():
            at += 1
        fields.append(data[start:at])
    assert fields[0] == b'P6' and fields[3] == b'255', 'not an 8-bit binary PPM'
    width, height = int(fields[1]), int(fields[2])
    return width, height, data[at + 1:at + 1 + width * height * 3]


def chunk(kind, body):
    return struct.pack('>I', len(body)) + kind + body + struct.pack('>I', zlib.crc32(kind + body))


def write_png(path, width, height, pixels, scale):
    rows = []
    for y in range(height):
        row = pixels[y * width * 3:(y + 1) * width * 3]
        wide = b''.join(row[x * 3:x * 3 + 3] * scale for x in range(width))
        rows.extend([b'\0' + wide] * scale)    # (filter 0: none)
    header = struct.pack('>IIBBBBB', width * scale, height * scale, 8, 2, 0, 0, 0)
    with open(path, 'wb') as f:
        f.write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header)
                + chunk(b'IDAT', zlib.compress(b''.join(rows), 9)) + chunk(b'IEND', b''))


if __name__ == '__main__':
    width, height, pixels = read_ppm(sys.argv[1])
    write_png(sys.argv[2], width, height, pixels, int(sys.argv[3]) if len(sys.argv) > 3 else 2)
