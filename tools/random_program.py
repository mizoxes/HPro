#!/usr/bin/env python3
"""random_program.py: a random integer program for the CPU-against-model
testbench (tb/cpu), in MASM syntax (HASM).

usage: random_program.py SEED COUNT [reg|memory|cache|io|full|wide|mem|widemem][x87|fastx87] > program.asm

Code at 0 (below 4 KB), data and the stack at 0x1000-0x1FFF, all inside the
8 KB the testbench preloads into both caches. The prologue sets every
register (EBX, ESI, EDI, EBP point into the data; ESP to its top); the body
is COUNT random instructions, run three times (HPro M4: the branch predictor
trained, then meeting other data), each pass from the prologue's pointers and
stack, with the data registers, the flags and memory as the last left them
(the passes counted at PASS_COUNT); the end is `jmp .` (the testbench stops
on it).
`reg` (HPro step 4, milestone M1; tb/core, `make core_random`): register and immediate instructions only, the
out-of-order skeleton's subset (no memory, no stack, no microcode).
`memory` (HPro milestone M2a): half `reg`, half memory operands (loads, stores, read-modify-writes of every
size), PUSH and POP, and stores followed closely by loads of the same bytes or of bytes they overlap.
`cache` (HPro milestone M2b): `memory`, with the data pointers among 8 regions 8 KB apart in the low 64 KB
(the data cache's sets, other tags), near the same few sets, and moving now and then: lines are evicted
and filled again, stores meet lines being filled, and accesses cross lines. And a pointer loaded from a
table of them (8 slots in one set: they miss) and used at once, as a load's or a store's address or as a
store's data: what a load's speculative wakeup must cancel when the load misses (HPro D21). With the
write-back cache (HPro D22): two stores waiting for the first's line, a load of it late, after they commit;
and a load across into KEN#'s uncached window from a line the cache holds dirty.
`io` (HPro milestone M2c): `cache`, with IN and OUT of every size at 32 ports (in the immediate, or in DX
set just before), some across a dword: each a cycle at the head (tb/core's ports count their reads).
`full` (HPro milestone M3, growing with it): `io`, and the decoders' direct instructions (M3a): XCHG,
MOVZX/MOVSX, SETcc, BSWAP, LAHF/SAHF, TEST eAX, MOV moffs, XLAT, PUSH and POP of memory, LEAVE, CALL and
RET (RET n), indirect CALL and JMP, JECXZ and the LOOPs, WAIT, CLD/STD, PUSHF/POPF (the arithmetic flags and DF);
segment overrides and ignored REP prefixes; MUL, IMUL (every form), DIV and IDIV (M3b; each divide's operands
set just before so its quotient fits: #DE is M6's); BT, BTS, BTR, BTC (r, r; r/m, imm), BSF, BSR (sources of 0
too), SHLD, SHRD (r/m, r, imm; r, r, CL), CMPXCHG and XADD r, r of every size (M3c); runs of up to four
prefixes, 66h anywhere among them, before instructions whose length it changes (M3d1, written as bytes);
the sequencer's (M3d2): PUSHA, POPA, ENTER, BT* m, r, SHLD/SHRD m, r, CL, CMPXCHG m, XADD m, CALL m, CALL ESP,
CPUID, RDTSC and the locked forms (LOCK on every lockable read-modify-write of memory, XCHG m, r); the string
instructions (M3d3), each size, without REP and with REP, REPE, REPNE, DF either way, a segment override.
`mem` (bring-up step 2, the memory-shape mode): the data pointers move among
regions 16 KB apart up to 1 MB (the same cache sets, other tags), so lines
are evicted and filled again, and accesses cross lines.
`x87` added to the mode (widex87 ...): about a third of the body is x87
instructions (~/HSoC/docs/notes/x87.md): loads, arithmetic, compares and stores of
every operand shape at the data pointers, the register forms, the control
word with every exception masked, the status word into AX and memory, now
and then an image, and the eight transcendentals (the testbench accepts
their last bit, HSoC D78).
The prologue initializes the FPU and puts some real values under the data
pointers; the end stores the whole state (FNSAVE) into the data, so what the
FPU holds reaches the testbench's memory compare.
`fastx87` (HPro M5b5, tb/core: `make core_random`): the same third of x87 instructions, but only the fast
path's (no divide, square root, transcendental, image or BCD), the stack followed so none faults, each pass
from FNINIT; no FNSAVE at the end (tb/core compares the x87's state at every retirement).
The assembler encodes everything, so the encodings come from neither the
CPU nor the model.
Brought over from HSoC (D1), with the `reg` mode added: tb/cpu and HSOC_IRQ name HSoC's CPU testbench,
whose HPro counterpart comes with the RTL (step 4, D9).
"""
import random, sys

seed, count = int(sys.argv[1]), int(sys.argv[2])
MODE = sys.argv[3] if len(sys.argv) > 3 else ""
WIDE = "wide" in MODE                                   # the whole integer set
MEM = "mem" in MODE and MODE != "memory"                # the memory-shape mode
REG = MODE == "reg"                                     # register and immediate instructions only (M1)
MEMORY = MODE in ("memory", "cache", "io", "full")      # M1's and memory operands, PUSH and POP (M2a)
CACHE = MODE in ("cache", "io", "full")                 # ... the data among regions in the same sets (M2b)
IO = MODE in ("io", "full")                             # ... IN and OUT (M2c)
FULL = MODE == "full"                                   # ... the decoders' direct instructions (M3a, M3b, M3c)
X87 = "x87" in MODE                                     # x87 instructions among the integer ones
FAST_X87 = "fastx87" in MODE                            # ... only the fast path's (HPro M5b5)
r = random.Random(seed)
REG32 = ["eax", "ecx", "edx", "ebx", "esi", "edi", "ebp"]           # (not esp: the stack must stay valid)
DATA = ["eax", "ecx", "edx"]                                          # (free to take any value)
REG8 = ["al", "cl", "dl", "ah", "ch", "dh"]
REG16 = ["ax", "cx", "dx"]
ALU = ["add", "or", "adc", "sbb", "and", "sub", "xor", "cmp"]
SHIFT = ["rol", "ror", "rcl", "rcr", "shl", "shr", "sar"]
CC = ["o", "no", "b", "ae", "e", "ne", "be", "a", "s", "ns", "p", "np", "l", "ge", "le", "g"]

def mem():
    base = r.choice(["ebx", "esi", "edi", "ebp"])
    form = r.randrange(3)
    if form == 0:
        return "[%s%+d]" % (base, r.randrange(-32, 32) * 4)
    if form == 1:
        return "[%s+ecx*%d%+d]" % (base, r.choice([1, 2, 4]), r.randrange(-8, 8) * 4) if False else "[%s%+d]" % (base, r.randrange(-60, 60))
    return "[%s]" % base

def size_ptr(bits):
    return {8: "byte ptr ", 16: "word ptr ", 32: "dword ptr "}[bits]

def reg(bits, data_only=False):
    if bits == 8:
        return r.choice(REG8)
    if bits == 16:
        return r.choice(REG16)
    return r.choice(DATA if data_only else REG32)

def region():
    """a data address: the region at 0x1000, or (mem) one of 63 more 16 KB apart, or (cache) one of 8, 8 KB
    apart, near their starts"""
    if CACHE:
        return 0x2000 * r.randrange(0, 8) + 0x1100 + r.randrange(0, 0x80)
    if MEM and r.randrange(4):
        return 0x4000 * r.randrange(1, 64) + 0x1100 + r.randrange(0, 0x700)
    return 0x1100 + r.randrange(0, 0x700)

# (cache) the pointer table, a slot in each region pointing into a region, and the handle table, a slot in
# each region pointing at a pointer: beyond every store's reach (the regions' data ends below 0x1200, the
# stack stays above 0x1C00), each table's slots in one cache set
POINTER_TABLE = [0x1800 + 0x2000 * k for k in range(8)]
HANDLE_TABLE = [0x1840 + 0x2000 * k for k in range(8)]
PASSES, PASS_COUNT = 3, 0x1A00          # (the count, beyond every store's reach too)

def pointer_chase():
    """a pointer loaded from the table (or through a handle), used at once"""
    base = r.choice(["ebx", "esi", "edi", "ebp"])
    if r.randrange(3):
        load = "mov %s, dword ptr [0%Xh]" % (base, r.choice(POINTER_TABLE))
    else:
        load = "mov %s, dword ptr [0%Xh]\n    mov %s, dword ptr [%s]" % (base, r.choice(HANDLE_TABLE), base, base)
    use = r.choice(["mov %s, dword ptr [%s%+d]" % (r.choice(DATA), base, r.randrange(-8, 8) * 4),
                    "add %s, dword ptr [%s%+d]" % (r.choice(DATA), base, r.randrange(-8, 8) * 4),
                    "mov dword ptr [%s%+d], %s" % (base, r.randrange(-8, 8) * 4, r.choice(DATA)),
                    "mov dword ptr [%s%+d], %s" % (r.choice(["ebx", "esi", "edi", "ebp"]), r.randrange(-8, 8) * 4, base)])
    return "%s\n    %s" % (load, use)

def pointer_reset():
    """put ESI, EDI back inside the data (after string instructions)"""
    if MEM:
        return "mov esi, 0%Xh\n    mov edi, 0%Xh" % (region(), region())
    return "mov esi, 0%Xh\n    mov edi, 0%Xh" % (0x1300 + r.randrange(0, 0x100), 0x1500 + r.randrange(0, 0x100))

def port_access():
    """IN or OUT at one of 32 ports, in the immediate or in DX (EDX's high half whatever it was); now and
    then after a load of memory at the port's address (the code's bytes: its line in the data cache, which
    a port must not hit)"""
    accumulator = r.choice(["al", "ax", "eax"])
    port = r.randrange(0, 32)
    inward = r.randrange(2)
    alias = "mov ecx, dword ptr [0%Xh]\n    " % port if r.randrange(3) == 0 else ""
    if r.randrange(2):
        return alias + ("in %s, %d" % (accumulator, port) if inward else "out %d, %s" % (port, accumulator))
    return alias + "mov dx, %d\n    %s" % (port, "in %s, dx" % accumulator if inward else "out dx, %s" % accumulator)

def string_instruction():
    """a string instruction (M3d3) on its own buffers (each region's 0x1300-0x17FF, past the data and below the
    tables: in region 7 inside KEN#'s uncached window), ESI, EDI, ECX and EBP saved around it: any of the seven,
    each size, without REP or with REP, REPE or REPNE (0 to 20 elements, 0 now and then), DF set now and then, a
    segment override on the source now and then; INS and OUTS at one of the 32 ports. The buffers aligned by 8 now
    and then, the destination now and then the source, or 8 or 16 bytes on or 8 back (a fast string's pairs reading
    what they wrote), up to 40 elements now and then. Run 1 to 4 times in a loop
    (EBP counts), ECX set by MOV ECX, imm32 (the front end knows it), or the same count otherwise, or one that
    changes each time: the sequencer's predicted batches, right and wrong"""
    aligned = not r.randrange(2)
    def buffer():
        return (0x2000 * r.randrange(8) + 0x1400 + r.randrange(0x100)) & (~7 if aligned else ~0)
    operation = r.choice(["movs", "cmps", "stos", "lods", "scas", "ins", "outs"])
    size = r.choice("bwd")
    compares = operation in ("cmps", "scas")
    repeat = r.choice(["", "rep ", "repe ", "repne "] if compares else ["", "rep ", "rep "])
    override = r.choice(["", "", "es ", "ds "]) if operation in ("movs", "cmps", "lods", "outs") else ""
    down = not r.randrange(4)
    count = r.choice([0, 1, 2, r.randrange(21), r.randrange(21), r.randrange(41)])
    source = buffer()
    destination = r.choice([buffer(), buffer(), source + r.choice([0, 8, 16, -8])])
    again = label()
    lines = ["push esi", "push edi", "push ecx", "push ebp", "mov ebp, %d" % r.randrange(1, 5),
             "%s:" % again, "mov esi, 0%Xh" % source, "mov edi, 0%Xh" % destination,
             r.choice(["mov ecx, %d" % count, "xor ecx, ecx\n    add ecx, %d" % count,
                       "lea ecx, [ebp*4+%d]" % (count - 4)])]
    if operation in ("ins", "outs"):
        lines.append("mov dx, %d" % r.randrange(32))
    if operation in ("stos", "scas"):
        lines.append("mov %s, %d" % ({"b": "al", "w": "ax", "d": "eax"}[size], r.choice([0, r.randrange(256)])))
    if down:
        lines.append("std")
    lines.append("%s%s%s%s" % (override, repeat, operation, size))
    if down:
        lines.append("cld")
    lines += ["dec ebp", "jnz %s" % again, "pop ebp", "pop ecx", "pop edi", "pop esi"]
    return "\n    ".join(lines)

LABEL = [0]
def label():
    LABEL[0] += 1
    return "L%d" % LABEL[0]

def direct():
    """one of M3a's direct instructions, M3b's multiplies and divides, M3c's bit and double-shift instructions,
    CMPXCHG and XADD (registers and memory), M3d1's prefixes and 66h forms, M3d2's sequenced instructions"""
    bits = r.choice([8, 16, 32, 32])
    k = r.randrange(26)
    if k == 25:
        return sequenced()
    if k == 24:
        return operand16_form()
    if k == 23:
        return prefix_run()
    if k >= 21:
        return bit_or_double_shift()
    if k == 20:
        return "%s %s, %s" % (r.choice(["cmpxchg", "xadd"]), reg(bits, True), reg(bits, True))
    if k == 18:
        return multiply(bits)
    if k == 19:
        return divide(bits)
    if k == 16:                                     # DF, seen by PUSHF
        return r.choice(["cld", "std", "%s\n    pushfd\n    pop edx" % r.choice(["cld", "std", "nop"])])
    if k == 17:                                     # POPF of the arithmetic flags, DF and ID (never TF or IF)
        return r.choice(["push 0%Xh\n    popfd" % (r.getrandbits(12) & 0xCD5 | r.choice([0, 0x200000])),
                         "pushfd\n    pop eax\n    xor eax, %s\n    push eax\n    popfd"
                         % r.choice(["400h", "200000h", "200400h"]),
                         "pushfd\n    %s\n    popfd" % register_only()])
    if k == 0:                                      # (with EAX: the one-byte 90h+r forms)
        return "xchg %s, %s" % (reg(bits, True), reg(bits, True))
    if k == 1:
        source = r.choice(REG8 + REG16 + ["byte ptr %s" % mem(), "word ptr %s" % mem()])
        wide = source in REG16 or source.startswith("word")
        return "%s %s, %s" % (r.choice(["movzx", "movsx"]), r.choice(DATA if wide else DATA + REG16), source)
    if k == 2:
        return "set%s %s" % (r.choice(CC), r.choice(REG8 + ["byte ptr %s" % mem()]))
    if k == 3:
        return r.choice(["bswap %s" % r.choice(DATA), "lahf", "sahf", "lahf\n    xor ah, %d\n    sahf" % r.randrange(256),
                         "fwait", "nop"])
    if k == 4:
        return "test %s, %d" % ({8: "al", 16: "ax", 32: "eax"}[bits], r.getrandbits(bits))
    if k == 5:                                      # MOV to or from an absolute address (A0h-A3h)
        acc = {8: "al", 16: "ax", 32: "eax"}[bits]
        address = "%s[0%Xh]" % (size_ptr(bits), region() + r.randrange(-4, 4))
        return "mov %s, %s" % (acc, address) if r.randrange(2) else "mov %s, %s" % (address, acc)
    if k == 6:                                      # (EBX + AL: inside the data)
        return "xlat"
    if k == 7:
        # (ESP-relative: POP m's address is ESP's after the pop)
        return r.choice(["push dword ptr %s" % mem(), "pop dword ptr %s" % mem(), "push dword ptr [esp+%d]" % (4 * r.randrange(4)),
                         "push %s\n    pop dword ptr [esp%+d]" % (r.choice(DATA), 4 * r.randrange(-2, 2)), "push esp\n    pop esp",
                         "push dword ptr %s\n    pop dword ptr %s" % (mem(), mem()), "push esp\n    pop eax"])
    if k == 8:                                      # (inside the frame, no EBP-relative operand)
        return "push ebp\n    mov ebp, esp\n    push %s\n    %s\n    leave" % (r.choice(REG32), register_only())
    if k == 9:                                      # CALL and RET: pushed arguments popped by RET n
        a, b = label(), label()
        n = r.choice([0, 0, 4, 8])
        call = r.choice(["call %s" % a, "mov edx, OFFSET %s\n    call edx" % a])
        m = mem()
        jump = r.choice(["jmp %s" % b, "mov ecx, OFFSET %s\n    jmp ecx" % b,
                         "mov dword ptr %s, OFFSET %s\n    jmp dword ptr %s" % (m, b, m)])
        pushes = "".join("push 0%Xh\n    " % r.getrandbits(16) for _ in range(n // 4))
        return "%s%s\n    %s\n%s:\n    %s\n    ret%s\n%s:" % (pushes, call, jump, a, register_only(),
                                                           " %d" % n if n else "", b)
    if k == 10:                                     # LOOP, LOOPE, LOOPNE with a small count; JECXZ
        a = label()
        if r.randrange(3) == 0:
            return "mov ecx, %d\n    jecxz @F\n    inc eax\n@@:" % r.randrange(2)
        return "mov ecx, %d\n%s:\n    %s\n    %s %s" % (r.randrange(1, 5), a,
                                                      r.choice(["inc eax", "add edx, 3", "nop", "cmp eax, edx"]),
                                                      r.choice(["loop", "loope", "loopne"]), a)
    if k == 11:                                     # a segment override (every base 0)
        return "mov %s, %s%s:%s" % (reg(bits, True), size_ptr(bits), r.choice(["es", "cs", "ss", "ds", "fs", "gs"]), mem())
    if k == 12:
        return "add %s%s:%s, %s" % (size_ptr(bits), r.choice(["es", "ss", "fs", "gs"]), mem(), reg(bits))
    if k == 13:                                     # an ignored REP or REPNE prefix (before no 66h: one prefix)
        return "db 0%Xh\n    %s" % (r.choice([0xF2, 0xF3]), r.choice(
            ["nop", "inc %s" % r.choice(DATA), "%s %s, %s" % (r.choice(ALU), r.choice(DATA), r.choice(REG32)),
             "mov %s, dword ptr %s" % (r.choice(DATA), mem()), "shl %s, %d" % (r.choice(DATA), r.randrange(32))]))
    if k == 14:
        return r.choice(["xchg eax, %s" % r.choice(DATA[1:]), "xchg ax, %s" % r.choice(REG16[1:])])
    return "%s %s, %s" % (r.choice(["movzx", "movsx"]), r.choice(DATA), r.choice(["al", "ah", "ch", "dh", "cx"]))

def wide():
    """the rest of the integer set (k >= 20)"""
    k = r.randrange(17)
    if k == 0:                                      # a string instruction, maybe repeated, either direction
        op = r.choice(["movsb", "movsw", "movsd", "stosb", "stosw", "stosd", "lodsb", "lodsw", "lodsd",
                       "scasb", "scasd", "cmpsb", "cmpsd"])
        rep = r.choice(["", "rep ", "repe ", "repne "]) if op[:4] in ("scas", "cmps") else r.choice(["", "rep "])
        return "%s\n    mov ecx, %d\n    %s\n    %s%s\n    cld\n    %s" % (
            pointer_reset(), r.randrange(0, 9), r.choice(["cld", "std"]), rep, op, pointer_reset())
    if k == 1:                                      # CALL and RET (with RET n sometimes)
        a, b = label(), label()
        n = r.choice([0, 0, 4, 8])
        pushes = n // 4
        m = mem()
        # the call: relative, through a register, or through memory; the jump
        # over the routine the same ways (HSoC D25: port T's loaded targets)
        call = r.choice(["call %s" % a, "mov edx, OFFSET %s\n    call edx" % a,
                         "mov dword ptr %s, OFFSET %s\n    call dword ptr %s" % (m, a, m)])
        jump = r.choice(["jmp %s" % b, "mov edx, OFFSET %s\n    jmp edx" % b,
                         "mov dword ptr %s, OFFSET %s\n    jmp dword ptr %s" % (m, b, m)])
        return ("%s\n    %s\n    %s\n%s:\n    %s\n    ret%s\n%s:" %
                ("\n    ".join(["push 0%Xh" % r.getrandbits(16)] * pushes) if pushes else "nop", call, jump, a, one(),
                 " %d" % n if n else "", b))
    if k == 2:                                      # LOOP, LOOPE, LOOPNE with a small count
        a = label()
        return "mov ecx, %d\n%s:\n    %s\n    %s %s" % (r.randrange(1, 5), a, r.choice(["inc eax", "add edx, 3", "nop"]),
                                                      r.choice(["loop", "loope", "loopne"]), a)
    if k == 3:                                      # DIV and IDIV with operands that can't fault
        if r.randrange(2):
            return "xor edx, edx\n    mov ecx, %d\n    div %s" % (r.randrange(1, 1 << 16), r.choice(["ecx", "cx", "cl"]) if False else "ecx")
        return "cdq\n    mov ecx, %d\n    idiv ecx" % (r.choice([-1, 1]) * r.randrange(1, 1 << 16))
    if k == 4:
        return "%s %s, %s" % (r.choice(["bt", "bts", "btr", "btc"]), r.choice(DATA), r.choice(DATA))
    if k == 5:
        return "%s %s, %d" % (r.choice(["bt", "bts", "btr", "btc"]), r.choice(DATA), r.randrange(32))
    if k == 6:
        return "%s %s, %s, %d" % (r.choice(["shld", "shrd"]), r.choice(DATA), r.choice(REG32), r.randrange(32))
    if k == 7:
        return "%s %s, %s, cl" % (r.choice(["shld", "shrd"]), r.choice(DATA), r.choice(REG32))
    if k == 8:
        # (every size: the byte forms read AH-DH through dest and source)
        bits = r.choice([8, 16, 32, 32])
        return "%s %s, %s" % (r.choice(["xadd", "cmpxchg"]), reg(bits, True), reg(bits, True))
    if k == 9:
        return "pushad\n    %s\n    popad" % one()
    if k == 10:
        return "push %d\n    pop %s%s" % (r.randrange(-1000, 1000), size_ptr(32), mem())
    if k == 11:
        # (inside, EBP is the new frame near the stack's top: no EBP-relative operand)
        return "enter %d, %d\n    %s\n    leave" % (r.randrange(0, 64) * 4, r.choice([0, 0, 1, 2, 3]),
                                                   r.choice(["inc eax", "add edx, ecx", "xor ecx, eax", "nop"]))
    if k == 12:
        return "%s %s, cl" % (r.choice(SHIFT), reg(r.choice([8, 16, 32]), True))
    if k == 13:
        return "bswap %s" % r.choice(DATA)
    if k == 14:
        return "%s %s, %s" % (r.choice(["bsf", "bsr"]), r.choice(DATA), r.choice(REG32))
    if k == 15:                                     # I/O (HSoC D68): IN, OUT by imm8 and DX, INS, OUTS; any port
        acc = r.choice(["al", "ax", "eax"])
        form = r.randrange(5)
        if form == 0:
            return "in %s, 0%Xh" % (acc, r.randrange(256))
        if form == 1:
            return "out 0%Xh, %s" % (r.randrange(256), acc)
        # (below the testbench's own ports at FF00h-FFFFh: the memory window,
        # the DMA doorbell, the expected lock count, whatever the access's
        # width; a dword at FFEFh had spilled into FFF0h)
        port = r.randrange(0, 0xFF00 - 4)
        if form == 2:
            return "mov dx, 0%Xh\n    in %s, dx" % (port, acc)
        if form == 3:
            return "mov dx, 0%Xh\n    out dx, %s" % (port, acc)
        return "%s\n    mov dx, 0%Xh\n    mov ecx, %d\n    %s%s\n    %s" % (
            pointer_reset(), port, r.randrange(0, 5), r.choice(["", "rep "]),
            r.choice(["insb", "insw", "insd", "outsb", "outsw", "outsd"]), pointer_reset())
    return "%s %s%s, %d" % (r.choice(ALU), size_ptr(32), mem(), r.randrange(-128, 128))

# adjacency (Fable's advice): instruction n + 1 or n + 2 reads exactly what n
# wrote, in every combination of sizes and lanes (AL, AH, AX, EAX of one
# register), so the bypasses' merges are exercised
LANES = {"eax": ["al", "ah", "ax", "eax"], "ecx": ["cl", "ch", "cx", "ecx"], "edx": ["dl", "dh", "dx", "edx"]}
def adjacent():
    base = r.choice(list(LANES))
    w, rd, rd2 = r.choice(LANES[base]), r.choice(LANES[base]), r.choice(LANES[base])
    writer = r.choice(["mov %s, %d" % (w, r.randrange(256)), "add %s, %d" % (w, r.randrange(-50, 50)),
                       "set%s %s" % (r.choice(CC), w) if w in ("al", "ah", "cl", "ch", "dl", "dh") else "inc %s" % w,
                       "mov %s, %s%s" % (w, size_ptr({"al": 8, "ah": 8, "cl": 8, "ch": 8, "dl": 8, "dh": 8, "ax": 16, "cx": 16, "dx": 16}.get(w, 32)), mem()),
                       "not %s" % w, "shl %s, %d" % (w, r.randrange(8))])
    def reader(x):
        bits = 8 if x in ("al", "ah", "cl", "ch", "dl", "dh") else 16 if x in ("ax", "cx", "dx") else 32
        other = r.choice({8: ["bl", "bh"], 16: ["bx"], 32: ["ebx", "esi"]}[bits])
        return r.choice(["add %s, %s" % (other if False else x, x), "xor %s, %d" % (x, r.randrange(256) if bits > 8 else r.randrange(128)),
                         "cmp %s, %s" % (x, x), "mov %s%s, %s" % (size_ptr(bits), mem(), x),
                         "test %s, %s" % (x, x), "push %s\n    pop %s" % ({8: "eax", 16: "eax", 32: x}[bits], {8: "eax", 16: "eax", 32: x}[bits])])
    # (the readers write no pointer register; ESI is reset after, as before)
    middle = r.choice(["", "nop\n    ", "inc ebx\n    dec ebx\n    "])
    return "%s\n    %s%s\n    %s\n    mov esi, 0%Xh" % (writer, middle, reader(rd), reader(rd2), 0x1300 + r.randrange(0, 0x100))

# address adjacency: a register written in one of its lanes right before an
# address reads it, as the base or a scaled index (D2's address bypass, the
# index forms, the four-input address's two clocks); loads and LEA only, the
# addresses kept inside the data
def address_adjacent():
    x = r.choice(["eax", "edx"])
    dst = r.choice([d for d in DATA if d != x])
    w = r.choice(LANES[x])
    if r.randrange(2):                                   # x as the base: a copy of EBX, one lane changed
        setup = "mov %s, ebx" % x
        writer = {0: "mov %s, %d" % (w, r.randrange(256)), 1: "mov %s, 0%Xh" % (w, r.randrange(0x10, 0x20)),
                  2: "mov %s, 0%Xh" % (w, r.randrange(0x1000, 0x1F00)),
                  3: "lea %s, [ebx%+d]" % (w, r.randrange(-64, 64))}[LANES[x].index(w)]
        use = r.choice(["[%s%+d]" % (x, r.randrange(-16, 16) * 4), "[%s]" % x, "[%s-1]" % x])
    else:                                                # x as a scaled index
        setup = "mov %s, %d" % (x, r.randrange(64))
        high = w in ("ah", "dh")
        writer = "mov %s, %d" % (w, r.randrange(2) if high else r.randrange(64))
        s = r.choice([1, 2] if high else [1, 2, 4, 8])
        use = r.choice(["[ebx+%s*%d%+d]" % (x, s, r.randrange(-16, 16) * 4), "[ebx+%s*%d]" % (x, s),
                        "[%s*%d+0%Xh]" % (x, s, 0x1100 + r.randrange(0x400)), "[ebp+%s*%d+%d]" % (x, s, r.randrange(1, 100))])
    reader = r.choice(["mov %s, dword ptr %s" % (dst, use), "add %s, dword ptr %s" % (dst, use), "lea %s, %s" % (dst, use),
                       "movzx %s, byte ptr %s" % (dst, use), "cmp word ptr %s, %d" % (use, r.randrange(-100, 100))])
    middle = r.choice(["", "nop\n    ", "inc ebx\n    dec ebx\n    "])
    return "%s\n    %s\n    %s%s" % (setup, writer, middle, reader)

def bit_memory():
    # BT m, r: the bit offset's signed byte part (INDEX_BITOFFSET), both sizes
    bits = r.choice([16, 32])
    v = r.randrange(-512, 512)
    reg = {16: "ax", 32: "eax"}[bits]
    return "mov eax, %d\n    %s %s[ebx], %s" % (v, r.choice(["bt", "bts", "btr", "btc"]), size_ptr(bits), reg)

# ---- the x87 (X87): every instruction here is bit-exact against the host's x87, but the transcendentals ----
X87_MEM_ARITH = ["fadd", "fmul", "fcom", "fcomp", "fsub", "fsubr", "fdiv", "fdivr"]
X87_INT_ARITH = ["fiadd", "fimul", "ficom", "ficomp", "fisub", "fisubr", "fidiv", "fidivr"]
X87_TRANSCENDENTAL = ["fsin", "fcos", "fsincos", "fptan", "fpatan", "f2xm1", "fyl2x", "fyl2xp1"]
X87_NO_OPERAND = ["fchs", "fabs", "ftst", "fxam", "fld1", "fldl2t", "fldl2e", "fldpi", "fldlg2", "fldln2", "fldz",
                  "fsqrt", "frndint", "fscale", "fprem", "fprem1", "fxtract", "fdecstp", "fincstp", "fnop",
                  "fcompp", "fucompp"]
# (control words: every exception masked; the four roundings, the three precisions)
X87_CONTROL = [0x037F, 0x077F, 0x0B7F, 0x0F7F, 0x027F, 0x007F, 0x067F, 0x0A7F, 0x0C7F]
# (values put under the data pointers: 1.5, -2.25, a denormal, infinity and a NaN as m32; pi and 1e300 as m64;
# pi and a large value as m80: lists of dwords)
X87_VALUES = [[0x3FC00000], [0xC0100000], [0x00000001], [0x7F800000], [0x7FC00001],
              [0x54442D18, 0x400921FB], [0x7F4A7C15, 0x7E37E43C],
              [0x2168C235, 0xC90FDAA2, 0x00004000], [0x00000000, 0x80000000, 0x00007FFE]]

def x87():
    k = r.randrange(26)
    st = "st(%d)" % r.randrange(8)
    if k < 3:
        return "%s %s%s" % (r.choice(["fld", "fld", "fild"]), r.choice(["dword ptr ", "qword ptr "]), mem())
    if k == 3:
        return r.choice(["fild word ptr %s", "fld tbyte ptr %s", "fbld tbyte ptr %s"]) % mem()
    if k < 7:
        return "%s %s%s" % (r.choice(X87_MEM_ARITH), r.choice(["dword ptr ", "qword ptr "]), mem())
    if k == 7:
        return "%s %s%s" % (r.choice(X87_INT_ARITH), r.choice(["word ptr ", "dword ptr "]), mem())
    if k < 10:
        op = r.choice(["fadd", "fmul", "fsub", "fsubr", "fdiv", "fdivr"])
        return r.choice(["%s st, %s" % (op, st), "%s %s, st" % (op, st), "%sp %s, st" % (op, st)])
    if k < 12:
        return "%s %s" % (r.choice(["fld", "fxch", "fst", "fstp", "fcom", "fcomp", "fucom", "fucomp", "ffree"]), st)
    if k < 14:
        return r.choice(X87_NO_OPERAND)
    if k == 14:
        return r.choice(X87_TRANSCENDENTAL)
    if k < 18:
        return "%s %s%s" % (r.choice(["fst", "fstp", "fstp"]), r.choice(["dword ptr ", "qword ptr "]), mem())
    if k == 18:
        return r.choice(["fstp tbyte ptr %s", "fbstp tbyte ptr %s", "fistp qword ptr %s"]) % mem()
    if k == 19:
        return "%s %s%s" % (r.choice(["fist", "fistp"]), r.choice(["word ptr ", "dword ptr "]), mem())
    if k < 22:
        return "fnstsw ax"
    if k == 22:
        return r.choice(["fnstsw word ptr %s", "fnstcw word ptr %s"]) % mem()
    if k == 23:                                             # the control word: by way of the stack's top
        return "push 0%Xh\n    fldcw word ptr [esp]\n    pop %s" % (r.choice(X87_CONTROL), r.choice(DATA))
    if k == 24:
        return r.choice(["fnclex", "fwait", "fwait", "fninit"])
    # (an image: the environment or the whole state stored, which leaves every exception masked, or stored and
    # loaded straight back, which leaves the state as it was; now and then in the 16-bit format: the W forms, the
    # operand-size prefix)
    at = "[%s%+d]" % (r.choice(["ebx", "esi", "edi", "ebp"]), r.randrange(-8, 8) * 4)
    image = r.choice(["fnstenv{w} {at}", "fnstenv{w} {at}", "fnsave{w} {at}", "fnstenv{w} {at}\n    fldenv{w} {at}",
                      "fnsave{w} {at}\n    frstor{w} {at}"])
    return image.format(w="w" if r.randrange(4) == 0 else "", at=at)

# The fast path's x87 (HPro M5b5, `fastx87`): the instructions built so far (M5c's divides and square root,
# M5d2's remainders, FRNDINT, FSCALE, FXTRACT, FBLD and FBSTP, M5d3's eight transcendentals among them), none
# that takes the long path (M5d's: the rest, the images, and the stack faults). Each pass starts
# from FNINIT, and the stack is followed here (which slots are empty), so no instruction overflows the
# stack or reads an empty register, but after an FSINCOS or FPTAN out of range (past 2^63), which pushes nothing.
FAST_MEMORY_ARITH = ["fadd", "fmul", "fcom", "fcomp", "fsub", "fsubr", "fdiv", "fdivr"]
FAST_REGISTER_ARITH = ["fadd", "fmul", "fsub", "fsubr", "fdiv", "fdivr"]
FAST_LOADS = ["fld dword ptr %s", "fld qword ptr %s", "fld tbyte ptr %s", "fild word ptr %s", "fild dword ptr %s",
              "fild qword ptr %s", "fbld tbyte ptr %s"]
FAST_STORES = ["fst dword ptr %s", "fst qword ptr %s", "fstp dword ptr %s", "fstp qword ptr %s",
               "fstp tbyte ptr %s", "fist word ptr %s", "fist dword ptr %s", "fistp word ptr %s",
               "fistp dword ptr %s", "fistp qword ptr %s", "fbstp tbyte ptr %s"]
fast_top, fast_empty = 0, [True] * 8                  # the stack: TOP, and each physical slot's emptiness

def fast_x87():
    """one x87 instruction of the fast path's, valid on the stack as it stands (and the stack after it)"""
    global fast_top, fast_empty
    def full(i):
        return not fast_empty[(fast_top + i) % 8]
    def push():
        global fast_top
        fast_top = (fast_top - 1) % 8
        fast_empty[fast_top] = False
    def pop():
        global fast_top
        fast_empty[fast_top] = True
        fast_top = (fast_top + 1) % 8
    room = not full(7)
    while True:
        k = r.randrange(16)
        i = r.randrange(8)
        if k < 3 and room:                                   # a load
            text = r.choice(FAST_LOADS) % mem() if k < 2 else \
                   r.choice(["fld1", "fldl2t", "fldl2e", "fldpi", "fldlg2", "fldln2", "fldz"])
            push()
            return text
        if k == 3 and room and full(i):
            push()
            return "fld st(%d)" % i
        if k == 4 and full(0):                               # memory operands
            op = r.choice(FAST_MEMORY_ARITH)
            if r.randrange(2):                               # m32 or m64; else FIADD ... m16 or m32
                text = "%s %s ptr %s" % (op, r.choice(["dword", "qword"]), mem())
            else:
                text = "fi%s %s ptr %s" % (op[1:], r.choice(["word", "dword"]), mem())
            if op == "fcomp":
                pop()
            return text
        if k in (5, 6) and full(0) and full(i):              # register operands
            op = r.choice(FAST_REGISTER_ARITH)
            form = r.randrange(3)                            # ST, ST(i); ST(i), ST; and pop
            if form == 2:
                pop()
            return ["%s st, st(%d)", "%s st(%d), st", "%sp st(%d), st"][form] % (op, i)
        if k == 7 and full(0) and full(i):                   # compares
            op = r.choice(["fcom", "fcomp", "fucom", "fucomp", "fxch"])
            if op.endswith("p"):
                pop()
            return "%s st(%d)" % (op, i)                     # (FXCH: both full, the names swap, both stay full)
        if k == 8 and full(0) and full(1):
            pops = r.randrange(3)
            for _ in range(pops):
                pop()
            return [r.choice(["fprem", "fprem1", "fscale"]), r.choice(["fpatan", "fyl2x", "fyl2xp1"]),
                    r.choice(["fcompp", "fucompp"])][pops]
        if k == 9 and full(0):
            if room and r.randrange(4) == 0:
                push()
                return r.choice(["fxtract", "fsincos", "fptan"])
            return r.choice(["fchs", "fabs", "ftst", "fsqrt", "frndint", "fsin", "fcos", "f2xm1"])
        if k == 10:
            text = r.choice(["fxam", "fnop", "fdecstp", "fincstp", "ffree st(%d)" % i])
            if text == "fdecstp":
                fast_top = (fast_top - 1) % 8
            elif text == "fincstp":
                fast_top = (fast_top + 1) % 8
            elif text.startswith("ffree"):
                fast_empty[(fast_top + i) % 8] = True
            return text
        if k == 11 and full(0):                              # stores
            text = r.choice(FAST_STORES) % mem()
            if " " in text and text.split()[0].endswith("p"):
                pop()
            return text
        if k == 12 and full(0):                              # to a register
            if r.randrange(2):
                fast_empty[(fast_top + i) % 8] = False
                return "fst st(%d)" % i
            fast_empty[(fast_top + i) % 8] = False
            pop()
            return "fstp st(%d)" % i
        if k == 13:
            return r.choice(["fnstsw ax", "fnstsw word ptr %s" % mem(), "fnstcw word ptr %s" % mem(), "fnclex"])
        if k == 14:                                          # the control word: by way of the stack's top
            return "push 0%Xh\n    fldcw word ptr [esp]\n    pop %s" % (r.choice(X87_CONTROL), r.choice(DATA))
        if k == 15 and r.randrange(8) == 0:
            fast_top, fast_empty = 0, [True] * 8
            return "fninit"

def register_only():
    """one instruction of M1's subset: registers and immediates, a forward Jcc"""
    bits = r.choice([8, 16, 32, 32, 32])
    k = r.randrange(13)
    if k == 11:                                 # by CL, now and then just after CL is written
        shift = "%s %s, cl" % (r.choice(SHIFT), reg(bits, True))
        return shift if r.randrange(2) else "%s cl, %d\n    %s" % (r.choice(ALU), r.randrange(0, 64), shift)
    if k == 12:
        return "lea %s, [%s+%s*%d%+d]" % (r.choice(DATA), r.choice(REG32), r.choice(REG32), r.choice([1, 2, 4, 8]),
                                           r.randrange(-1000, 1000))
    if k == 0:
        return "%s %s, %s" % (r.choice(ALU), reg(bits, True), reg(bits))
    if k == 1:
        return "%s %s, %d" % (r.choice(ALU), reg(bits, True), r.randrange(-128, 128))
    if k == 2:
        return "mov %s, %s" % (reg(bits, True), reg(bits))
    if k == 3:
        return "mov %s, %d" % (reg(bits, True), r.randrange(-128, 128) if bits == 8 else r.getrandbits(bits) - (1 << (bits - 1)))
    if k == 4:
        return "%s %s" % (r.choice(["inc", "dec", "not", "neg"]), reg(bits, True))
    if k == 5:
        return "%s %s, %d" % (r.choice(SHIFT), reg(bits, True), r.randrange(0, 32))
    if k == 6:
        return "%s %s, 1" % (r.choice(SHIFT), reg(bits, True))
    if k == 7:
        return "lea %s, [%s%+d]" % (r.choice(DATA), r.choice(REG32), r.randrange(-1000, 1000))
    if k == 8:
        return "test %s, %s" % (reg(bits, True), reg(bits))
    if k == 9:
        return r.choice(["clc", "stc", "cmc", "nop", "cbw", "cwde", "cdq"])
    return "j%s @F\n    inc %s\n@@:" % (r.choice(CC), r.choice(DATA))

def memory_operand():
    """one instruction of M2a's memory forms"""
    bits = r.choice([8, 16, 32, 32, 32])
    k = r.randrange(14)
    if k == 13:
        # a store whose address comes late (through a pointer loaded from memory), then a load of its bytes
        # whose address is ready at once: the load must wait for the store's address
        holder, pointer = r.choice(["ebx", "esi", "edi", "ebp"]), r.choice(["ebx", "esi", "edi", "ebp"])
        slot, offset = r.randrange(-8, 8) * 4 + 64, r.randrange(-16, 16) * 4
        return "mov dword ptr [%s%+d], %s\n    mov edx, dword ptr [%s%+d]\n    mov %s[edx%+d], %s\n    mov %s, %s[%s%+d]" % (
            holder, slot, pointer, holder, slot, size_ptr(bits), offset,
            reg(bits) if bits != 32 else r.choice(["eax", "ecx"]), reg(bits, True), size_ptr(bits), pointer,
            offset + r.randrange(-2, 3))
    if k == 0:
        return "%s %s, %s%s" % (r.choice(ALU), reg(bits, True), size_ptr(bits), mem())
    if k == 1:
        return "%s %s%s, %s" % (r.choice(ALU), size_ptr(bits), mem(), reg(bits))
    if k == 2:
        return "%s %s%s, %d" % (r.choice(ALU), size_ptr(bits), mem(), r.randrange(-128, 128))
    if k == 3:
        return "mov %s, %s%s" % (reg(bits, True), size_ptr(bits), mem())
    if k == 4:
        return "mov %s%s, %s" % (size_ptr(bits), mem(), reg(bits))
    if k == 5:
        return "mov %s%s, %d" % (size_ptr(bits), mem(), r.getrandbits(bits) - (1 << (bits - 1)))
    if k == 6:
        return "%s %s%s" % (r.choice(["inc", "dec", "not", "neg"]), size_ptr(bits), mem())
    if k == 7:
        count = r.choice(["%d" % r.randrange(0, 32), "1", "cl"])
        return "%s %s%s, %s" % (r.choice(SHIFT), size_ptr(bits), mem(), count)
    if k == 8:
        return r.choice(["test %s%s, %s" % (size_ptr(bits), mem(), reg(bits)),
                         "test %s%s, %d" % (size_ptr(bits), mem(), r.randrange(-128, 128) if bits == 8 else r.getrandbits(bits) - (1 << (bits - 1)))])
    if k == 9:
        return r.choice(["push %s" % r.choice(REG32 + ["esp"]), "push %d" % r.randrange(-1000, 1000),
                         "push 0%Xh" % r.getrandbits(32)])
    if k == 10:
        return "pop %s" % r.choice(DATA)
    if k == 11:
        return "push %s\n    pop %s" % (r.choice(REG32), r.choice(DATA))
    # a store, then soon a load of the same bytes, of some of them, or of bytes around them
    base = r.choice(["ebx", "esi", "edi", "ebp"])
    offset = r.randrange(-16, 16) * 4
    store_bits, load_bits = r.choice([8, 16, 32]), r.choice([8, 16, 32])
    middle = r.choice(["", "nop\n    ", "add eax, ecx\n    "])
    return "mov %s[%s%+d], %s\n    %s mov %s, %s[%s%+d]" % (
        size_ptr(store_bits), base, offset + r.randrange(0, 4), reg(store_bits), middle, reg(load_bits, True),
        size_ptr(load_bits), base, offset + r.randrange(-2, 4))

def multiply(bits):
    """MUL or IMUL of eAX by a register or memory (into AX, or eDX:eAX), or IMUL r, r/m (, imm)"""
    source = r.choice([reg(bits), reg(bits), "%s%s" % (size_ptr(bits), mem())])
    form = r.randrange(3) if bits != 8 else 0
    if form == 0:
        return "%s %s" % (r.choice(["mul", "imul"]), source)
    if form == 1:
        return "imul %s, %s" % (reg(bits, True), source)
    immediate = r.choice([r.randrange(-128, 128), r.getrandbits(bits) - (1 << (bits - 1))])
    return "imul %s, %s, %d" % (reg(bits, True), source, immediate)

def prefix_run():
    """1-4 prefixes (segment overrides, REP, REPNE, 66h anywhere among them), then an instruction whose length
    66h changes, as bytes: ALU r/m, imm (a register, or [EBX+d8]), ALU r/m, imm8, MOV r, imm, TEST eAX, imm;
    or whose form it changes: MOVZX, MOVSX r, [EBX+d8] (a 32-bit MOVZX loads straight into its register)"""
    # (no CS override: these write memory)
    run = [r.choice([0x26, 0x36, 0x3E, 0x64, 0x65, 0xF2, 0xF3]) for _ in range(r.randrange(0, 4))]
    operand16 = r.randrange(2) or not run
    if operand16:
        run.insert(r.randrange(len(run) + 1), 0x66)
    def immediate():
        return list(r.getrandbits(16 if operand16 else 32).to_bytes(2 if operand16 else 4, "little"))
    target = r.randrange(3)                         # EAX, ECX, EDX
    k = r.randrange(5)
    if k == 4:
        body = [0x0F, r.choice([0xB6, 0xB7, 0xBE, 0xBF]), 0x43 | target << 3, r.randrange(-16, 16) & 0xFF]
    elif k == 0:
        op = r.randrange(8)
        body = [0x81] + (r.choice([[0xC0 | op << 3 | target], [0x43 | op << 3, r.randrange(-16, 16) & 0xFF]])) + immediate()
    elif k == 1:
        body = [0x83, 0x43 | r.randrange(8) << 3, r.randrange(-16, 16) & 0xFF, r.getrandbits(8)]
    elif k == 2:
        body = [0xB8 | target] + immediate()
    else:
        body = [0xA9] + immediate()
    return "db " + ", ".join("0%02Xh" % b for b in run + body)

def operand16_form():
    """a form 66h changes beyond an immediate's size (the stack's word accesses, a branch's 16-bit target, LEA
    r16, BSWAP r16) or one of the model's aliases (TEST /1, MOV r/m, imm and POP r/m with any reg field), as
    bytes where the assembler has no spelling; a skipped INC EAX (40h) shows a branch taken"""
    def b(*bytes_):
        return "db " + ", ".join("0%02Xh" % (x & 0xFF) for x in bytes_)
    t = r.randrange(3)                              # EAX, ECX, EDX
    d8 = r.randrange(-16, 16) & 0xFC
    junk = "or %s, 0%X0000h" % (["eax", "ecx", "edx"][t], r.randrange(1, 0x10000))
    a, c = label(), label()
    k = r.randrange(16)
    if k == 0:
        return "push %s\n    pop %s" % (r.choice(REG16), r.choice(["ax", "cx", "dx"]))
    if k == 1:                                      # PUSH imm16, imm8 (as a word)
        return "%s\n    pop %s" % (r.choice([b(0x66, 0x68, r.getrandbits(8), r.getrandbits(8)), b(0x66, 0x6A, r.getrandbits(8))]),
                                   r.choice(["ax", "cx", "dx", "eax"]))
    if k == 2:                                      # (TF and IF stay clear)
        return "pushfw\n    pop ax\n    xor ax, 0%Xh\n    push ax\n    popfw" % (r.getrandbits(12) & 0xCD5)
    if k == 3:                                      # POP SP (5Ch, 8Fh C4h): SP moved n bytes, then ESP back
        n = 2 * r.randrange(-2, 3)
        return "push sp\n    add word ptr [esp], %d\n    %s\n    sub esp, %d" % (n, r.choice(["pop sp", b(0x66, 0x8F, 0xC4)]), n)
    if k == 4:                                      # POP r/m with a reg field not 0; PUSH, POP m16
        return r.choice(["push %s\n    %s" % (r.choice(REG32), b(0x8F, 0xC0 | r.randrange(1, 8) << 3 | t)),
                         "%s\n    %s" % (b(0x66, 0xFF, 0x73, d8), b(0x66, 0x8F, 0x43 | r.randrange(8) << 3, d8))])
    if k == 5:                                      # LEAVE with 66h: ESP is EBP's plus 2
        return "push ebp\n    mov ebp, esp\n    push %s\n    %s\n    %s\n    add esp, 2" % (
            r.choice(REG32), register_only(), b(0x66, 0xC9))
    if k == 6:                                      # CALL rel16, then RET or RET 2 (a word pushed first)
        if r.randrange(2):
            return b(0x66, 0xE8, 2, 0, 0xEB, 2, 0x66, 0xC3)
        return b(0x66, 0x6A, r.getrandbits(8), 0x66, 0xE8, 2, 0, 0xEB, 4, 0x66, 0xC2, 2, 0)
    if k == 7:                                      # JMP rel16, rel8; Jcc rel16
        return r.choice([b(0x66, 0xE9, 1, 0, 0x40), b(0x66, 0xEB, 1, 0x40),
                         "%s\n    %s" % (register_only(), b(0x66, 0x0F, 0x80 | r.randrange(16), 1, 0, 0x40))])
    if k == 8:                                      # LOOP, LOOPE, LOOPNE, JECXZ with 66h (still ECX)
        return "mov ecx, %d\n    %s" % (r.randrange(3), b(0x66, r.choice([0xE0, 0xE1, 0xE2, 0xE3]), 1, 0x40))
    if k == 9:                                      # JMP r16, m16: the high word dropped
        reg32 = ["eax", "ecx", "edx"][t]
        if r.randrange(2):
            return "mov %s, OFFSET %s\n    %s\n    %s\n    inc eax\n%s:" % (reg32, a, junk, b(0x66, 0xFF, 0xE0 | t), a)
        return "mov dword ptr [ebx%+d], OFFSET %s\n    %s\n    inc eax\n%s:" % (
            (d8 ^ 0x80) - 0x80, a, b(0x66, 0xFF, 0x63, d8), a)
    if k == 10:                                     # CALL r16, then RET with 66h
        reg32 = ["eax", "ecx", "edx"][t]
        return "mov %s, OFFSET %s\n    %s\n    %s\n    jmp %s\n%s:\n    %s\n%s:" % (
            reg32, a, junk, b(0x66, 0xFF, 0xD0 | t), c, a, b(0x66, 0xC3), c)
    if k == 11:                                     # LEA r16 (into a data register: the others are pointers)
        return b(0x66, 0x8D, 0x43 | t << 3, r.getrandbits(8))
    if k == 12:                                     # BSWAP r16 (undefined: the low word cleared, the model's)
        return b(0x66, 0x0F, 0xC8 | t)
    if k == 13:                                     # TEST r/m, imm by /1
        return r.choice([b(0xF7, 0xC8 | t, *r.getrandbits(32).to_bytes(4, "little")), b(0xF6, 0xC8 | t, r.getrandbits(8)),
                         b(0xF7, 0x4B, d8, *r.getrandbits(32).to_bytes(4, "little"))])
    if k == 14:                                     # MOV r/m, imm by a reg field not 0
        return r.choice([b(0xC7, 0xC0 | r.randrange(1, 8) << 3 | t, *r.getrandbits(32).to_bytes(4, "little")),
                         b(0xC6, 0x43 | r.randrange(1, 8) << 3, d8, r.getrandbits(8))])
    return "%s\n    pop %s" % (b(0x66, 0xFF, 0xF0 | r.randrange(8)), r.choice(["ax", "cx", "dx"]))   # PUSH r16 by FFh /6

def sequenced():
    """M3d2's instructions past four micro-ops: PUSHA, POPA (a saved data register changed between them, or
    ESP's slot, which POPA skips), ENTER (any level; LEAVE, or for 66h ESP's add and POP BP, undoes it),
    BT* m, r (the offset reaching a dword before or after; an indexed address now and then), SHLD, SHRD m, r,
    CL, CMPXCHG m, r (equal now and then), XADD m, r, CALL m and CALL ESP (ESP moved to a label first, so
    its push overwrites code already run); CPUID (leaves 0, 1 and others; EBX, a data pointer, saved around
    it) and RDTSC (the testbench checks its value and gives it to the model); the locked forms (LOCK on each
    lockable read-modify-write of memory, XCHG m, r; the bus slave checks the locked sequence); the string
    instructions (string_instruction: M3d3's sequencer); now and then a 66h alone before one written as 32-bit, passed on
    to it over its clocks (66h, 3Eh: the 66h a prefix before a prefix)"""
    def b(*bytes_):
        return "db " + ", ".join("0%02Xh" % (x & 0xFF) for x in bytes_)
    bits = r.choice([16, 32, 32])
    passed = "db 66h, 3Eh\n    " if bits == 32 and not r.randrange(3) else ""
    m = "%s%s" % (size_ptr(bits), mem())
    a, c = label(), label()
    k = r.randrange(12)
    if k == 11:
        return string_instruction()
    if k == 0:                                      # (slots: EAX 7, ECX 6, EDX 5, ESP 3)
        slot = r.choice([7, 6, 5, 3])
        between = r.choice([register_only(), "mov %s[esp+%d], 0%Xh" % (size_ptr(bits), slot * bits // 8,
                                                                          r.getrandbits(bits))])
        if bits == 32:
            return "%spushad\n    %s\n    %spopad" % (passed, between, passed)
        return "%s\n    %s\n    %s" % (b(0x66, 0x60), between, b(0x66, 0x61))
    if k == 1:
        size, level = r.choice([0, 4, r.randrange(0x60)]), r.choice([0, 0, 1, 2, r.randrange(32)])
        enter = b(*([0x66] if bits == 16 else []), 0xC8, size, size >> 8, level)
        if bits == 32:
            return "%s\n    %s\n    leave" % (enter, register_only())
        return "%s\n    %s\n    add esp, %d\n    %s" % (enter, register_only(), size + 2 * (level & 31), b(0x66, 0x5D))
    if k == 2:                                      # (the offset from -64 to 95 bits: within the data)
        operand = r.choice([m, m, "%s[ebx+edx*%d%+d]" % (size_ptr(bits), r.choice([1, 2, 4]), 4 * r.randrange(-4, 4))])
        index = "mov edx, %d\n    " % r.randrange(4) if "edx*" in operand else ""
        offset = {16: "cx", 32: "ecx"}[bits]
        return "%smov ecx, %d\n    %s%s %s, %s" % (index, r.randrange(-64, 96), passed,
                                                  r.choice(["bt", "bts", "btr", "btc"]), operand, offset)
    if k == 3:
        count = "mov cl, %d\n    " % r.choice([0, 1, r.randrange(32), r.randrange(256)]) if r.randrange(2) else ""
        return "%s%s%s %s, %s, cl" % (count, passed, r.choice(["shld", "shrd"]), m, reg(bits, True))
    if k == 4:
        bits = r.choice([8, 16, 32, 32])
        m = "%s%s" % (size_ptr(bits), mem())
        acc = {8: "al", 16: "ax", 32: "eax"}[bits]
        equal = "mov %s, %s\n    " % (acc, m) if r.randrange(2) else ""
        return "%s%scmpxchg %s, %s" % (equal, passed if bits == 32 else "", m, reg(bits, True))
    if k == 5:
        bits = r.choice([8, 16, 32, 32])
        return "%sxadd %s%s, %s" % (passed if bits == 32 else "", size_ptr(bits), mem(), reg(bits, True))
    if k == 6:                                      # CALL m (66h: a word's target)
        if bits == 32:
            return "mov dword ptr [ebx+8], OFFSET %s\n    call dword ptr [ebx+8]\n    jmp %s\n%s:\n    %s\n    ret\n%s:" % (
                a, c, a, register_only(), c)
        return "mov dword ptr [ebx+8], OFFSET %s\n    %s\n    jmp %s\n%s:\n    %s\n%s:" % (
            a, b(0x66, 0xFF, 0x53, 8), c, a, b(0x66, 0xC3), c)
    if k == 7:                                      # CALL ESP: the return address popped, ESP put back; in the
        call = "call esp" if bits == 32 else b(0x66, 0xFF, 0xD4)   # last pass only (its push writes over its own
        return ("cmp dword ptr [0%Xh], 1\n    jne %s\n    "          # bytes: code written is M4d's)
                "mov ecx, esp\n    mov esp, OFFSET %s\n    %s\n%s:\n    pop %s\n    mov esp, ecx\n%s:" % (
                    PASS_COUNT, c, a, call, a, "edx" if bits == 32 else "dx", c))
    if k == 9:                                      # (BTS m, r's offset kept within the data, as above)
        bits = r.choice([8, 16, 32, 32])
        m = "%s%s" % (size_ptr(bits), mem())
        source = r.choice([reg(bits, True), str(r.randrange(-128, 128))])
        return r.choice([
            "lock %s %s, %s" % (r.choice(["add", "or", "adc", "sbb", "and", "sub", "xor"]), m, source),
            "lock %s %s" % (r.choice(["inc", "dec", "not", "neg"]), m),
            "lock xadd %s, %s" % (m, reg(bits, True)),
            "mov %s, %s\n    lock cmpxchg %s, %s" % ({8: "al", 16: "ax", 32: "eax"}[bits], m, m, reg(bits, True))
            if r.randrange(2) else "lock cmpxchg %s, %s" % (m, reg(bits, True)),
            "xchg %s, %s" % (m, reg(bits, True)),
            "mov ecx, %d\n    lock %s %s%s, %s" % (r.randrange(-64, 96), r.choice(["bts", "btr", "btc"]),
                                                 size_ptr(bits if bits > 8 else 32), mem(),
                                                 "cx" if bits == 16 else "ecx")
            if r.randrange(2) else "lock %s %s%s, %d" % (r.choice(["bts", "btr", "btc"]),
                                                       size_ptr(bits if bits > 8 else 32), mem(), r.randrange(256))])
    if k == 8:
        return r.choice(["push ebx\n    mov eax, %d\n    cpuid\n    pop ebx" % r.choice([0, 1, r.randrange(2, 1 << 31)]),
                         "rdtsc"])
    return "push %s\n    pop %s" % (r.choice(REG32), r.choice(DATA))   # (a short one between)

def bit_or_double_shift():
    """BT* r, r or r/m, imm; BSF or BSR r, r/m (now and then of 0); SHLD or SHRD r/m, r, imm or r, r, CL"""
    bits = r.choice([16, 32, 32])
    operand = r.choice([reg(bits, True), reg(bits, True), "%s%s" % (size_ptr(bits), mem())])
    k = r.randrange(5)
    if k == 0:
        return "%s %s, %s" % (r.choice(["bt", "bts", "btr", "btc"]), reg(bits, True), reg(bits))
    if k == 1:
        return "%s %s, %d" % (r.choice(["bt", "bts", "btr", "btc"]), operand, r.randrange(64))
    if k == 2:
        scan = "%s %s, %s" % (r.choice(["bsf", "bsr"]), reg(bits, True), operand)
        return scan if r.randrange(3) or operand[0] == "w" else "mov %s, 0\n    %s" % (operand, scan)
    if k == 3:
        return "%s %s, %s, %d" % (r.choice(["shld", "shrd"]), operand, reg(bits), r.choice([0, r.randrange(32)]))
    shift = "%s %s, %s, cl" % (r.choice(["shld", "shrd"]), reg(bits, True), reg(bits))
    return shift if r.randrange(2) else "mov cl, %d\n    %s" % (r.choice([0, r.randrange(256)]), shift)

def divide(bits):
    """DIV or IDIV of eDX:eAX (a byte's AX) by a divisor in a register or memory, set just before, with the
    dividend's high half set (or sign-extended) so the quotient fits its size"""
    signed = r.randrange(2)
    top = 1 << bits
    magnitude = r.randrange(6, top >> signed) if r.randrange(2) else r.randrange(6, 64)
    divisor = -magnitude if signed and r.randrange(2) else magnitude
    high = {8: "ah", 16: "dx", 32: "edx"}[bits]
    if signed:
        extend = r.choice([{8: "cbw", 16: "cwd", 32: "cdq"}[bits],
                           "mov %s, %d" % (high, r.randrange(-(magnitude // 2) + 1, magnitude // 2))])
    else:
        extend = "mov %s, %d" % (high, r.randrange(magnitude))
    register = {8: r.choice(["cl", "ch", "dl", "dh"]), 16: "cx", 32: "ecx"}[bits]
    if r.randrange(3):
        setup, operand = "mov %s, %d" % (register, divisor), register
    else:
        operand = "%s%s" % (size_ptr(bits), mem())
        setup = "mov %s, %d" % (operand, divisor)
    return "%s\n    %s\n    %s %s" % (setup, extend, "idiv" if signed else "div", operand)

def one():
    if REG:
        return register_only()
    if FULL and r.randrange(3) == 0:                # M3a's direct instructions
        return direct()
    if IO and r.randrange(6) == 0:                  # IN or OUT
        return port_access()
    if CACHE and r.randrange(8) == 0:               # a data pointer moves to another region
        return "mov %s, 0%Xh" % (r.choice(["ebx", "esi", "edi", "ebp"]), region())
    if CACHE and r.randrange(8) == 0:               # a pointer from the table, used at once
        return pointer_chase()
    # ... then a store (and maybe one right behind it, elsewhere, as in the stack's line, which stays: the two
    # wait for the first's line together),
    # and a load in the first's line, at once or late (its address waiting for EDX, 0 after a chain of
    # multiplies: the stores committed by then, the line maybe still coming)
    if CACHE and r.randrange(8) == 0:
        base = r.choice(["ebx", "esi", "edi", "ebp"])
        offset = r.randrange(0, 4) * 4
        behind = r.choice(["", "mov dword ptr [%s], %s\n    " % (r.choice(["%s%+d" % (r.choice(["ebx", "esi", "edi", "ebp"]),
                                                                                r.randrange(-8, 8) * 4), "esp-4"]),
                                                             r.choice(REG32))])
        late = r.choice(["", "xor edx, edx\n    " + "imul edx, edx\n    " * r.randrange(1, 8)])
        return "mov %s, 0%Xh\n    mov dword ptr [%s%+d], %s\n    %s%smov %s, dword ptr [%s%s%+d]" % (
            base, region() & ~15, base, offset, r.choice(REG32), behind, late, r.choice(DATA), base,
            "+edx" if late else "", r.choice([offset, (offset + 4 * r.randrange(1, 4)) % 16]))
    # a store just below KEN#'s uncached window (tb/core/bus_slave.h: 0xE000 to 0xFFFF, on odd bus seeds), and a load
    # across into it: the oldest load's access, its first bytes from the cache's line
    if CACHE and r.randrange(32) == 0:
        return "mov dword ptr [0DFFCh], %s\n    mov %s, dword ptr [0%Xh]" % (
            r.choice(REG32), r.choice(DATA), r.choice([0xDFFD, 0xDFFE, 0xDFFF]))
    if MEMORY:
        return register_only() if r.randrange(2) else memory_operand()
    if X87 and r.randrange(3) == 0:
        return fast_x87() if FAST_X87 else x87()
    if MEM and r.randrange(12) == 0:                # a data pointer moves to another region
        return "mov %s, 0%Xh" % (r.choice(["ebx", "ebp"]), region())
    k = r.randrange(34 if WIDE else 20)
    if k >= 32:
        return address_adjacent()
    if k == 31:
        return bit_memory()
    if k == 30:
        return "xlat"
    if k >= 26:
        return adjacent()
    if k >= 20:
        return wide()
    bits = r.choice([8, 16, 32, 32, 32])
    if k == 0:
        return "%s %s, %s" % (r.choice(ALU), reg(bits, True), reg(bits))
    if k == 1:
        return "%s %s, %d" % (r.choice(ALU), reg(bits, True), r.randrange(-128, 128))
    if k == 2:
        return "%s %s, %s%s" % (r.choice(ALU), reg(bits, True), size_ptr(bits), mem())
    if k == 3:
        return "%s %s%s, %s" % (r.choice(ALU), size_ptr(bits), mem(), reg(bits))
    if k == 4:
        return "mov %s, %s" % (reg(bits, True), reg(bits))
    if k == 5:
        return "mov %s, %s%s" % (reg(bits, True), size_ptr(bits), mem())
    if k == 6:
        return "mov %s%s, %s" % (size_ptr(bits), mem(), reg(bits))
    if k == 7:
        return "%s %s" % (r.choice(["inc", "dec", "not", "neg"]), reg(bits, True))
    if k == 8:
        return "%s %s, %d" % (r.choice(SHIFT), reg(bits, True), r.randrange(0, 32))
    if k == 9:
        return "%s %s, 1" % (r.choice(SHIFT), reg(bits, True))
    if k == 10:
        return "%s %s" % (r.choice(["mul", "imul"]), reg(bits))
    if k == 11:
        return "push %s\n    pop %s" % (r.choice(REG32), r.choice(DATA))
    if k == 12:
        return "lea %s, %s" % (r.choice(DATA), mem())
    if k == 13:
        return "%s %s, %s" % (r.choice(["movzx", "movsx"]), r.choice(DATA), r.choice(REG8 + REG16))
    if k == 14:
        return "test %s, %s" % (reg(bits, True), reg(bits))
    if k == 15:
        return "set%s %s" % (r.choice(CC), r.choice(REG8 + ["byte ptr %s" % mem()]))
    if k == 16:
        return r.choice(["clc", "stc", "cmc", "nop", "cbw", "cwde", "cdq", "lahf", "sahf",
                         "pushfd\n    pop edx", "pushfd\n    pop ecx", "pushfw\n    pop dx"])
    if k == 17:
        return "j%s @F\n    inc %s\n@@:" % (r.choice(CC), r.choice(DATA))
    if k == 18:
        return "imul %s, %s" % (r.choice(DATA), r.choice(REG32))
    return "xchg %s, %s" % (reg(bits, True), reg(bits, True))

print("_start:")
DATA_VALUES = [("eax", r.getrandbits(32)), ("ecx", r.getrandbits(32)), ("edx", r.getrandbits(32))]
POINTERS = [("ebx", region() if MEM or CACHE else 0x1100 + r.randrange(0, 0x100)),
            ("esi", region() if MEM or CACHE else 0x1300 + r.randrange(0, 0x100)),
            ("edi", region() if MEM or CACHE else 0x1500 + r.randrange(0, 0x100)),
            ("ebp", region() if MEM or CACHE else 0x1700 + r.randrange(0, 0x100)),
            ("esp", 0x1FF0)]
for name, value in DATA_VALUES + POINTERS:
    print("    mov %s, 0%Xh" % (name, value))
if CACHE:
    for pointer, handle in zip(POINTER_TABLE, HANDLE_TABLE):
        print("    mov dword ptr [0%Xh], 0%Xh\n    mov dword ptr [0%Xh], 0%Xh" % (
            pointer, region(), handle, r.choice(POINTER_TABLE)))
if X87:
    print("    fninit")
    for base in ("ebx", "esi", "edi", "ebp"):               # some real values under each data pointer
        offset = r.randrange(-8, 0) * 4
        for value in r.sample(X87_VALUES, 4):
            for dword in value:
                print("    mov dword ptr [%s%+d], 0%Xh" % (base, offset, dword))
                offset += 4
print("    mov dword ptr [0%Xh], %d\npass:" % (PASS_COUNT, PASSES))
for name, value in POINTERS:
    print("    mov %s, 0%Xh" % (name, value))
if FAST_X87:
    print("    fninit")                                     # (each pass the stack the generator followed)
for _ in range(count):
    print("    " + one())
print("    dec dword ptr [0%Xh]\n    jnz pass" % PASS_COUNT)
if X87 and not FAST_X87:
    print("    fnsave [1900h]")                             # the whole state into the data (compared at the end)
print("    jmp $")
