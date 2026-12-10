#!/usr/bin/env python3
"""latency.py: each instruction's latency on the core against the Pentium Pro's (D3, D21: no instruction
slower). An instruction's latency is measured as a dependency chain of it, run on tb/core with the fastest
bus: the clocks of a chain of 3N links less those of N, over 2N (what the program does around the chain
cancels). The Pentium Pro's latencies are Agner Fog's (~/hcore/docs/ref/p6-timings-agner.txt, the load's
from his manual) until Intel's Optimization Manual (242816) is found.

usage: latency.py HASM VCORE WORKDIR   (exit 1 when an instruction is slower than on the Pentium Pro)
Each milestone adds its instructions to CASES.
"""
import re, subprocess, sys

hasm, vcore, work = sys.argv[1:4]

# name, the prologue, one link of the chain, the links in it, the Pentium Pro's clocks a link
CASES = [
    ("add r,r",          "mov ecx, 1",                                    "add eax, ecx",               1, 1),
    ("inc r",            "",                                              "inc eax",                    1, 1),
    ("shl r,i",          "",                                              "shl eax, 1",                 1, 1),
    ("lea r,m",          "mov ecx, 1",                                    "lea eax, [eax+ecx*2+4]",     1, 1),
    ("mov r,r",          "",                                              "mov ecx, eax\n    mov eax, ecx", 2, 1),
    ("add r,m (via r)",  "mov ebx, 1100h\n    mov dword ptr [ebx], 1",   "add eax, dword ptr [ebx]",   1, 1),
    ("mov r,m (load)",   "mov eax, 1100h\n    mov dword ptr [eax], eax",  "mov eax, dword ptr [eax]",   1, 3),
]
N = 64

def clocks(name, prologue, link, length):
    path = "%s/chain" % work
    with open(path + ".asm", "w") as f:
        f.write("_start:\n    mov eax, 0\n    mov esp, 1FF0h\n")
        if prologue:
            f.write("    %s\n" % prologue)
        for _ in range(length):
            f.write("    %s\n" % link)
        f.write("    jmp $\n")
    subprocess.run([hasm, path + ".asm", "-o", path + ".bin"], check=True)
    run = subprocess.run([vcore, path + ".bin", "0"], capture_output=True, text=True)
    found = re.search(r"passed \(\d+ instructions, (\d+) clocks", run.stdout)
    if not found:
        sys.exit("latency: %s failed on the core:\n%s%s" % (name, run.stdout, run.stderr))
    return int(found.group(1))

slower = 0
print("%-18s %8s %12s" % ("instruction", "HPro", "Pentium Pro"))
for name, prologue, link, links, p6 in CASES:
    per_link = (clocks(name, prologue, link, 3 * N) - clocks(name, prologue, link, N)) / (2 * N * links)
    over = per_link > p6 + 0.05
    slower += over
    print("%-18s %8.2f %12d%s" % (name, per_link, p6, "   SLOWER" if over else ""))
if slower:
    sys.exit("latency: %d instructions slower than on the Pentium Pro" % slower)
print("latency: no instruction slower than on the Pentium Pro")
