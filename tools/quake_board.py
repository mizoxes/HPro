#!/usr/bin/env python3
"""quake_board.py OUT_DIR: the screen tools/quake_board.tcl saved from the board (vram.bin, 320x200 bytes;
palette.bin, 256 words of 00RRGGBBh) as OUT_DIR/screen.png (640x400), and its console printed (console.bin, the
board's ring, a character a word; console_count.txt, the characters written: past 4096 the ring's oldest is at
the count)."""
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ppm_to_png import write_png  # noqa: E402

WIDTH, HEIGHT = 320, 200


def save_screen_png(out, path, scale):
    """OUT's vram.bin through its palette.bin, as a PNG at path, each pixel scale x scale"""
    vram = open(os.path.join(out, 'vram.bin'), 'rb').read()[:WIDTH * HEIGHT]
    palette = struct.unpack('<256I', open(os.path.join(out, 'palette.bin'), 'rb').read()[:1024])
    pixels = b''.join(bytes((palette[i] >> 16 & 255, palette[i] >> 8 & 255, palette[i] & 255)) for i in vram)
    write_png(path, WIDTH, HEIGHT, pixels, scale)


if __name__ == '__main__':
    out = sys.argv[1]
    save_screen_png(out, os.path.join(out, 'screen.png'), 2)
    console = os.path.join(out, 'console.bin')
    if os.path.exists(console):
        words = open(console, 'rb').read()
        text = ''.join(chr(words[k]) for k in range(0, len(words), 4))
        count = int(open(os.path.join(out, 'console_count.txt')).read())
        if count > 4096:
            text = text[count % 4096:] + text[:count % 4096]
        print(text, end='')
    print('quake_board.py: %s' % os.path.join(out, 'screen.png'))
