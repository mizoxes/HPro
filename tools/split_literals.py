#!/usr/bin/env python3
"""split_literals.py: a Verilog file with each very long sized hex number made
a concatenation of shorter ones, the same value (the FO4 flow's, after sv2v:
the x87's tables are numbers of tens of thousands of digits, past what Yosys's
scanner can hold in a token).

usage: tools/split_literals.py < IN.v > OUT.v
"""
import re
import sys

DIGITS = 1024                         # the most hex digits a piece


def split(match):
    width, digits = int(match.group(1)), match.group(2).replace('_', '')
    if len(digits) <= DIGITS:
        return match.group(0)
    digits = digits.rjust((width + 3) // 4, '0')
    pieces = [digits[max(0, end - DIGITS):end] for end in range(len(digits), 0, -DIGITS)][::-1]
    widths = [4 * len(piece) for piece in pieces]
    widths[0] -= 4 * len(digits) - width          # (the top piece holds the bits the width leaves)
    return '{' + ', '.join(f"{w}'h{piece}" for w, piece in zip(widths, pieces)) + '}'


sys.stdout.write(re.sub(r"(\d+)'h([0-9a-fA-F_]+)", split, sys.stdin.read()))
