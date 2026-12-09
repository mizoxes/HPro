#!/usr/bin/env python3
"""area.py: the transistor estimate (spec §7) from a Yosys JSON netlist.

usage: area.py NETLIST.json TOP

Logic: each generic cell weighted as static CMOS: an inverter 2, NAND and
NOR 4, AND, OR and the one-inverted forms 6, XOR, XNOR and a 2:1
multiplexer 10, a flip-flop with its enable and reset 24. Arrays: every
sram instance (rtl/lib/sram.sv, a black box here) by its parameters: 6
transistors a cell for one read port, 8 for two; per column (a bit line
pair, precharge, sense amplifier, write driver) 20 a port; per row (decoder,
word line driver) 20 a port; at the cheapest of 1, 2, 4 or 8 words a row,
with an f:1 column multiplexer per output bit and read port (10 each).
Modules are counted per instance, down the hierarchy from TOP."""
import json, sys
from collections import defaultdict

WEIGHT = {"NOT": 2, "BUF": 0, "NAND": 4, "NOR": 4, "XOR": 10, "XNOR": 10, "MUX": 10, "NMUX": 10}

def weight(cell):
    if "DFF" in cell or "DLATCH" in cell:
        return 24
    return WEIGHT.get(cell.strip("$_"), 6)

def sram_transistors(words, bits, reads):
    return min(words * bits * (6 if reads == 1 else 8) + bits * f * 20 * (reads + 1)
               + -(-words // f) * 20 * (reads + 1) + bits * (f - 1) * 10 * reads for f in (1, 2, 4, 8))

def main():
    modules = json.load(open(sys.argv[1]))["modules"]
    top = sys.argv[2]
    logic, flops, arrays = defaultdict(int), defaultdict(int), []
    def walk(name, path):
        for cell in modules[name]["cells"].values():
            typ = cell["type"]
            if typ.startswith("$_"):
                logic[path] += weight(typ)
                flops[path] += "DFF" in typ
            elif "sram" in typ:
                p = {k: int(v, 2) if isinstance(v, str) else v for k, v in cell["parameters"].items()}
                arrays.append((path, p.get("WORDS", 64), p.get("BITS", 32), p.get("READS", 1)))
            elif typ in modules:
                walk(typ, typ.split("\\")[-1])
    walk(top, top)
    print("%-40s %11s %7s" % ("module (all instances)", "transistors", "flops"))
    for m in sorted(logic, key=lambda m: -logic[m]):
        print("%-40s %11d %7d" % (m[:40], logic[m], flops[m]))
    total_logic = sum(logic.values())
    print("%-40s %11d\n" % ("logic", total_logic))
    total_arrays = 0
    for path, words, bits, reads in arrays:
        t = sram_transistors(words, bits, reads)
        total_arrays += t
        print("%-40s %11d   (%d x %d, %d read port%s)" % ("sram in " + path[:32], t, words, bits, reads, "s" * (reads > 1)))
    print("%-40s %11d\n%-40s %11d" % ("arrays", total_arrays, "total", total_logic + total_arrays))

if __name__ == "__main__":
    main()
