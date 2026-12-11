#!/usr/bin/env python3
"""latency.py: each instruction's latency on the core against the Pentium Pro's (D3, D21: no instruction
slower). An instruction's latency is measured as a dependency chain of it, run on tb/core with the fastest
bus: the clocks of a chain of 3N links less those of N, over 2N (what the program does around the chain
cancels). The Pentium Pro's latencies are Agner Fog's (~/hcore/docs/ref/p6-timings-agner.txt, the load's
from his manual); where his row is blank or missing, the chain of the instruction's micro-ops, by the counts in
Intel's Optimization Manual (242816-003, Appendix C: XADD r, r 4, CMPXCHG r, r microcoded). The string
instructions are throughput, a link setting its pointers (and count) first: without REP, the P6 decodes one a
clock (MOVS, CMPS two, by its sequencer); with REP, Agner's micro-op counts at its three a clock, REP MOVS ca. 6n, REP STOS ca. 5n, REP LODS 10+6n, REP(N)E SCAS 12+7n, REP(N)E CMPS 12+9n, and from
64 elements with the pointers aligned by 8 his fast strings (pentopt, 26.3): REP MOVSD 215+2n, REP STOSD
185+1.5n.

usage: latency.py HASM VCORE WORKDIR   (exit 1 when an instruction is slower than on the Pentium Pro)
Each milestone adds its instructions to CASES.
"""
import re, subprocess, sys

hasm, vcore, work = sys.argv[1:4]

# name, the prologue, one link of the chain, the instructions in a link, the Pentium Pro's clocks an instruction
CASES = [
    ("add r,r",          "mov ecx, 1",                                    "add eax, ecx",               1, 1),
    ("inc r",            "",                                              "inc eax",                    1, 1),
    ("shl r,i",          "",                                              "shl eax, 1",                 1, 1),
    ("shl r,cl",         "",                                              "shl ecx, cl",                1, 1),
    ("rol r,cl",         "",                                              "rol ecx, cl",                1, 1),
    ("rcl r,1",          "",                                              "rcl eax, 1",                 1, 2),
    ("rcr r,cl",         "",                                              "rcr ecx, cl",                1, 6),
    ("adc r,r",          "mov ecx, 1",                                    "adc eax, ecx",               1, 2),
    ("sbb r,i",          "",                                              "sbb eax, 3",                 1, 2),
    ("neg, not",         "",                                              "neg eax\n    not eax",      2, 1),
    ("inc, dec",         "",                                              "inc eax\n    dec eax",      2, 1),
    ("cdq",              "",                                              "cdq\n    mov eax, edx",    2, 1),
    ("add r8,r8",        "",                                              "add al, ah",                 1, 1),
    ("lea r,m",          "mov ecx, 1",                                    "lea eax, [eax+ecx*2+4]",     1, 1),
    ("lea r16,m",        "",                                              "db 66h, 8Dh, 40h, 04h",      1, 1),   # LEA AX, [EAX+4]
    ("mov r,r",          "",                                              "mov ecx, eax\n    mov eax, ecx", 2, 1),
    ("add r,m (via r)",  "mov ebx, 1100h\n    mov dword ptr [ebx], 1",   "add eax, dword ptr [ebx]",   1, 1),
    ("mov r,m (load)",   "mov eax, 1100h\n    mov dword ptr [eax], eax",  "mov eax, dword ptr [eax]",   1, 3),
    # a store and the load of it (forwarded): the store's data micro-op, then the load (1 + 3 a pair)
    ("mov m,r; mov r,m", "mov ebx, 1100h",                                "mov dword ptr [ebx], eax\n    mov eax, dword ptr [ebx]", 2, 2),
    ("push r; pop r",    "",                                              "push eax\n    pop eax",     2, 2),
    ("push r16; pop r16", "",                                             "push ax\n    pop ax",       2, 2),
    ("add m,r (memory)", "mov ebx, 1100h\n    mov dword ptr [ebx], 0",   "add dword ptr [ebx], 1",     1, 5),
    # M3a
    ("movzx r,r",        "",                                              "movzx eax, al",              1, 1),
    ("movsx r,r",        "",                                              "movsx eax, ax",              1, 1),
    ("bswap r",          "",                                              "bswap eax",                  1, 1),
    ("cwde",             "",                                              "cwde",                       1, 1),
    ("setcc r",          "",                                              "cmp eax, 0\n    setz al",   2, 1),
    ("lahf, sahf",       "",                                              "lahf\n    sahf",            2, 1),
    ("xchg r,r",         "",                                              "xchg eax, ecx",              1, 2),
    ("xlat",             "mov ebx, 1100h\n    mov dword ptr [ebx], 0",   "xlat",                       1, 4),
    # M3b: the multiplies (each half of MUL's product: MUL EDX chains both), the divides (the remainder
    # below the divisor, so a chain of them never overflows)
    ("imul r,r",         "mov ecx, 3",                                    "imul eax, ecx",              1, 4),
    ("imul r,r,i",       "",                                              "imul eax, eax, 3",           1, 4),
    ("imul r,m",         "mov ebx, 1100h\n    mov dword ptr [ebx], 3",   "imul eax, dword ptr [ebx]",  1, 4),
    ("mul r32",          "mov ecx, 3",                                    "mul ecx",                    1, 4),
    ("mul edx",          "",                                              "mul edx",                    1, 4),
    ("mul r16",          "mov ecx, 3",                                    "mul cx",                     1, 4),
    ("imul r8",          "mov ecx, 3",                                    "imul cl",                    1, 4),
    ("div r32",          "mov ecx, 7\n    mov edx, 0",                    "div ecx",                    1, 39),
    ("idiv r32",         "mov ecx, 7\n    mov edx, 0",                    "idiv ecx",                   1, 39),
    ("div r16",          "mov ecx, 7\n    mov edx, 0",                    "div cx",                     1, 23),
    ("div r8",           "mov ecx, 7",                                    "div cl",                     1, 19),
    # M3c (BSF, SHLD: two micro-ops on the Pentium Pro; XADD four; CMPXCHG microcoded: their chains)
    ("bt r,r; adc",      "mov ecx, 5",                                    "bt eax, ecx\n    adc eax, 0", 2, 1),
    ("bts r,r",          "mov ecx, 5",                                    "bts eax, ecx",               1, 1),
    ("btc r,i",          "",                                              "btc eax, 7",                 1, 1),
    ("bsf r,r",          "",                                              "bsf eax, eax",               1, 2),
    ("bsr r,r",          "mov eax, 1",                                    "bsr eax, eax\n    inc eax",  2, 1.5),
    ("shld r,r,i",       "",                                              "shld eax, ecx, 3",           1, 2),
    ("shrd r,r,cl",      "mov ecx, 3",                                    "shrd eax, edx, cl",          1, 2),
    ("shld cl->r",       "",                                              "shld eax, edx, cl\n    mov ecx, eax", 2, 1.5),
    ("xadd r,r",         "mov ecx, 1",                                    "xadd eax, ecx",              1, 2),
    ("xadd r8,r8 (ah)",  "",                                              "xadd al, ah",                1, 2),
    ("cmpxchg r,r",      "mov edx, 1",                                    "cmpxchg ecx, edx",           1, 2),
    # M3d2, the sequencer's (the Pentium Pro's microcode, Agner giving no latency): through memory, the chain on
    # the path as add m,r's (the load's 3, the operation's, the store's forwarding 1: SHLD's 2, CMPXCHG's compare
    # and select); PUSHA and POPA at Agner's throughput, 8 each (8 stores, 8 loads, one a clock); ENTER i,0 at
    # its 12 p01 micro-ops on two ports, LEAVE at 1: 3.5 each
    ("xadd m,r (memory)", "mov ebx, 1100h\n    mov dword ptr [ebx], 0\n    mov ecx, 1", "xadd dword ptr [ebx], ecx", 1, 5),
    ("btc m,r (memory)", "mov ebx, 1100h\n    mov dword ptr [ebx], 0\n    mov ecx, 37", "btc dword ptr [ebx], ecx", 1, 5),
    ("shld m,r,cl",      "mov ebx, 1100h\n    mov dword ptr [ebx], 0\n    mov ecx, 3", "shld dword ptr [ebx], edx, cl", 1, 6),
    ("cmpxchg m,r",      "mov ebx, 1100h\n    mov dword ptr [ebx], 0\n    mov ecx, 1", "cmpxchg dword ptr [ebx], ecx", 1, 6),
    ("pushad (+ add)",   "",                                              "pushad\n    add esp, 32",  1, 8),
    ("popad (+ sub)",    "",                                              "sub esp, 32\n    popad",    1, 8),
    ("pushad; popad",    "",                                              "pushad\n    popad",        2, 8),
    ("enter i,0; leave", "",                                              "db 0C8h, 8, 0, 0\n    leave", 2, 3.5),
    # (8 a link after the pointers' moves, a clock: the P6 decodes one a clock, MOVS and CMPS in two)
    ("8 movsd",          "", "mov esi, 3000h\n    mov edi, 5000h\n    %s" % "\n    ".join(["movsd"] * 8), 1, 1 + 16),
    ("8 cmpsd",          "", "mov esi, 3000h\n    mov edi, 5000h\n    %s" % "\n    ".join(["cmpsd"] * 8), 1, 1 + 16),
    ("8 stosd",          "", "mov edi, 5000h\n    %s" % "\n    ".join(["stosd"] * 8),                     1, 1 + 8),
    ("8 lodsd",          "", "mov esi, 3000h\n    %s" % "\n    ".join(["lodsd"] * 8),                     1, 1 + 8),
    ("8 scasd",          "", "mov edi, 5000h\n    %s" % "\n    ".join(["scasd"] * 8),                     1, 1 + 8),
    ("rep movsd 1",      "", "mov esi, 3000h\n    mov edi, 5000h\n    mov ecx, 1\n    rep movsd",   1, (3 + 6) / 3),
    ("rep movsd 8",      "", "mov esi, 3000h\n    mov edi, 5000h\n    mov ecx, 8\n    rep movsd",   1, (3 + 48) / 3),
    ("rep movsb 16",     "", "mov esi, 3000h\n    mov edi, 5000h\n    mov ecx, 16\n    rep movsb",  1, (3 + 96) / 3),
    ("rep movsd 256",    "", "mov esi, 3000h\n    mov edi, 5000h\n    mov ecx, 256\n    rep movsd", 1, (3 + 215 + 512) / 3),
    ("rep stosd 8",      "", "mov edi, 5000h\n    mov ecx, 8\n    rep stosd",                       1, (2 + 40) / 3),
    ("rep stosd 256",    "", "mov edi, 5000h\n    mov ecx, 256\n    rep stosd",                     1, (2 + 185 + 384) / 3),
    ("rep lodsd 8",      "", "mov esi, 3000h\n    mov ecx, 8\n    rep lodsd",                       1, (2 + 10 + 48) / 3),
    ("repne scasd 8",    "mov eax, 1", "mov edi, 5000h\n    mov ecx, 8\n    repne scasd",           1, (2 + 12 + 56) / 3),
    ("repe cmpsd 8",     "", "mov esi, 3000h\n    mov edi, 5000h\n    mov ecx, 8\n    repe cmpsd",  1, (3 + 12 + 72) / 3),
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
for name, prologue, link, instructions, p6 in CASES:
    each = (clocks(name, prologue, link, 3 * N) - clocks(name, prologue, link, N)) / (2 * N * instructions)
    over = each > p6 + 0.05
    slower += over
    print("%-18s %8.2f %12g%s" % (name, each, p6, "   SLOWER" if over else ""))
if slower:
    sys.exit("latency: %d instructions slower than on the Pentium Pro" % slower)
print("latency: no instruction slower than on the Pentium Pro")
