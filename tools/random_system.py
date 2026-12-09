#!/usr/bin/env python3
"""random_system.py: a random system-code program for tb/cpu and the model (bring-up step 3,
~/HSoC/docs/notes/bringup.md), in MASM syntax (HASM), built like tests/programs (it includes testlib.inc).

usage: random_system.py SEED COUNT STAGE [hlt] [debug] > program.asm     (STAGE: A to E, step 3's stages)

testlib.inc builds the GDT, the IDT and the TSS, loads them, and reloads the segments (ring 0, flat). The
body is COUNT random instructions, plain integer ones among system ones; the end is PASS (OUT 84h, EAX
= 0, then HLT). The pools are cumulative, by the stage that makes them run on the CPU:
  A  the system registers, ring 0, no events: SGDT/SIDT, LGDT/LIDT of the same tables, CR0/CR2/CR3
     reads and writes (CR0's MP, EM, TS, WP toggled), CLTS, WBINVD, CLI/STI, PUSHF and POPF of random
     flags (IOPL, IF and ID included, TF kept 0; POPF with 66h too), CPUID, RDTSC.
  B  segments: DS/ES/FS/GS loads from the GDT's loadable selectors, SS between two stacks, PUSH/POP
     and MOV of segment registers, reads through FS/GS within each segment's limit, LAR/LSL/VERR/VERW
     on any selector, STR, ARPL, far JMP/CALL/RETF through three code segments.
  C  faults, each checked by TRY/CATCH (vector and error code): #DE, #UD, #GP for a null selector's use,
     a limit, a read-only write and a selector past the GDT, #NP, INT n, INT 3, INTO, and a REP STOSD
     faulting at its limit in the middle (ECX, EDI at the element).
  D  external interrupts: the gates of NMI and 20h-2Fh go to a handler that counts and returns
     (tb/cpu's HSOC_IRQ schedule raises them), and IF is set at the start; long REP MOVSB runs (an
     interrupt between elements); with `hlt`, HLT instructions (an interrupt wakes the core).
  E  paging (~/HSoC/docs/notes/paging.md): identity tables for 16 MB are built and CR0.PG set at the start; a
     window of eight linear pages (500000h-507FFFh) maps to four frames (600000h-603FFFh, each holding a
     small routine, MOV EAX, imm32 and RET) or is not present, the mapping changed at random (the PTE
     written, then INVLPG or a CR3 reload); loads, stores, dwords across two window pages, calls into the
     routines through any alias, the routines' immediates patched through another alias (self-modifying
     code through a second mapping), and the faults of a not-present page caught (#PF, read or write).
     CR3 writes reload the tables' base (stage A's random values would unmap everything).
With `debug` (any stage from C; Intel's i486 PRM ch. 11), #DB's gate goes to a handler that counts
and clears DR6, and the pools add: data breakpoints (DR0-DR3, reads and writes or writes, 1, 2 or 4
bytes) on rs_data, which the plain instructions and stage D's string moves use; instruction breakpoints
on labels a few instructions on; TF regions (single-stepping whatever runs: faults, far transfers,
interrupts; never across a HLT); DR7 cleared. The count ends in ESI before PASS, so every trap's place is
compared with the model's, instruction by instruction.
Every handler's first instruction leaves ECX alone (tb/cpu's catch_up needs it for REP strings).
The assembler encodes everything, so the encodings come from neither the CPU nor the model.
Brought over from HSoC unchanged (D1): tb/cpu and HSOC_IRQ name HSoC's CPU testbench, whose
HPro counterpart comes with the RTL (step 4, D9); until then these programs run on the model.
"""
import random, sys

seed, count, stage = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
HLT = "hlt" in sys.argv[4:]                               # HLT in the body: only where interrupts arrive (tb/cpu's HSOC_IRQ)
DEBUG = "debug" in sys.argv[4:]                           # breakpoints and single-stepping (stage C on: TRY/CATCH)
assert stage in ("A", "B", "C", "D", "E"), "STAGE: A, B, C, D or E"
LEVEL = "ABCDE".index(stage)
assert not DEBUG or LEVEL >= 2, "debug: stage C or later (the testlib's TSS and segments)"
r = random.Random(seed)
DATA = ["eax", "ecx", "edx", "esi", "edi", "ebp"]          # free registers (EBX points at rs_data, ESP is the stack)
ALU = ["add", "or", "adc", "sbb", "and", "sub", "xor", "cmp"]
checks = [1000]                                              # CATCH's check numbers
labels = [0]

def label():
    labels[0] += 1
    return "rs%d" % labels[0]

def check_number():
    checks[0] += 1
    return checks[0]

def data_offset(size=4):
    return r.randrange(0, 256 - size) & ~(size - 1 if size > 1 else 0)

def plain():
    k = r.randrange(6)
    a, b = r.choice(DATA), r.choice(DATA)
    if k == 0:
        return "%s %s, %s" % (r.choice(ALU), a, b)
    if k == 1:
        return "%s %s, 0%Xh" % (r.choice(ALU), a, r.getrandbits(32))
    if k == 2:
        return "mov [ebx+%d], %s" % (data_offset(), a)
    if k == 3:
        return "mov %s, [ebx+%d]" % (a, data_offset())
    if k == 4:
        return "lea %s, [%s+%s*%d+%d]" % (a, b, r.choice(DATA), r.choice([1, 2, 4, 8]), r.randrange(-99, 99))
    return "%s %s, %d" % (r.choice(["shl", "shr", "sar", "rol"]), a, r.randrange(32))

# ---- stage A: the system registers ----
def stage_a():
    k = r.randrange(12)
    reg = r.choice(["eax", "ecx", "edx", "esi", "edi"])
    if k == 0:
        return "%s [ebx+%d]" % (r.choice(["sgdt", "sidt"]), data_offset(8))
    if k == 1:
        return r.choice(["lgdt fword ptr [gdt_pointer]", "lidt fword ptr [idt_pointer]"])
    if k == 2:
        return "mov %s, %s" % (reg, r.choice(["cr0", "cr2", "cr3"]))
    if k == 3:                                               # CR0: MP, EM, TS or WP toggled (never PG, CD, NW)
        return "mov %s, cr0\n    xor %s, 0%Xh\n    mov cr0, %s" % (reg, reg, r.choice([2, 4, 8, 0x10000]), reg)
    if k == 4:
        if LEVEL >= 4 and r.randrange(2):                    # (paging: CR3 keeps the tables' base, its write flushes the TLBs)
            return "mov %s, PD\n    mov cr3, %s" % (reg, reg)
        return "mov %s, 0%Xh\n    mov %s, %s" % (reg, r.getrandbits(32), "cr2" if LEVEL >= 4 else r.choice(["cr2", "cr3"]), reg)
    if k == 5:
        return r.choice(["clts", "wbinvd"])
    if k == 6:
        return r.choice(["cli", "sti"]) if LEVEL < 3 else "sti"    # (stage D keeps interrupts on)
    if k == 7:
        return "pushfd\n    pop %s" % reg
    if k == 8:                                               # POPF: random status flags, DF, IOPL and IF; TF and NT 0
        value = (r.getrandbits(32) & 0x203ED5) | 2           # (ID, bit 21, too: CPUID's detection)
        if LEVEL >= 3:
            value |= 0x200
        debug_state["tf"] = False                            # (TF 0: a TF region ends here)
        if r.randrange(4) == 0:                              # (POPF with 66h: the low word only)
            return "push 0%Xh\n    popfw" % (value & 0xFFFF)
        return "push 0%Xh\n    popfd" % value
    if k == 9:
        return "mov eax, %d\n    cpuid\n    mov ebx, OFFSET rs_data" % r.randrange(3)
    if k == 10:                                              # (the counter: the CPU's sample, given to the model)
        return "rdtsc"
    return plain()

# ---- stage B: segments ----
# the selectors FS and GS may hold, with the offsets a read through them may use (None: no reads)
FS_GS = {"DATA0": (0, 0x7FFF0), "RO0": (0, 0x7FFF0), "DATA3": (0, 0x7FFF0), "DATA2": (0, 0x7FFF0),
         "CODE0": (0, 0x7FFF0), "CONF0": (0, 0x7FFF0), "SMALL0": (0, 0xFFC), "DOWN0": (0x1000, 0x1FFC), "0": None}
held = {"fs": "DATA0", "gs": "DATA0"}
# the code segments a far transfer goes to (stage E's window is past CODE1M's 1 MB limit: not there)
CODE_SEGMENTS = ["CODE0", "CONF0"] + ([] if LEVEL >= 4 else ["CODE1M"])

def stage_b():
    k = r.randrange(10)
    if k == 0:                                               # a data segment register
        sreg = r.choice(["fs", "gs"])
        sel = r.choice(list(FS_GS))
        held[sreg] = sel
        return "mov ax, %s\n    mov %s, ax" % (sel, sreg)
    if k == 1:                                               # DS and ES among the flat writable ones
        return "mov ax, %s\n    mov %s, ax" % (r.choice(["DATA0", "DATA3", "DATA2"]), r.choice(["ds", "es"]))
    if k == 2:                                               # SS between the two stacks (the same top)
        return "mov ax, %s\n    mov ss, ax" % r.choice(["DATA0", "STACK0LIM"])
    if k == 3:                                               # a read through FS or GS
        sreg = r.choice(["fs", "gs"])
        span = FS_GS[held[sreg]]
        if span is None:
            return plain()
        return "mov %s, %s:[0%Xh]" % (r.choice(DATA), sreg, r.randrange(span[0], span[1]) & ~3)
    if k == 4:
        s1 = r.choice(["ds", "es", "fs", "gs", "cs", "ss"])
        return r.choice(["push %s\n    pop eax" % s1, "mov ax, %s" % s1, "mov [ebx+%d], %s" % (data_offset(2), s1),
                         "push ds\n    pop %s" % r.choice(["es", "ds"])])
    if k == 5:
        return "mov ax, 0%Xh\n    %s %s, ax" % (r.randrange(0, 0x90), r.choice(["lar", "lsl"]), r.choice(["ecx", "edx"]))
    if k == 6:
        return "mov ax, 0%Xh\n    %s ax" % (r.randrange(0, 0x90), r.choice(["verr", "verw"]))
    if k == 7:
        return r.choice(["str ax", "str word ptr [ebx+%d]" % data_offset(2),
                         "mov ax, 0%Xh\n    mov dx, 0%Xh\n    arpl ax, dx" % (r.randrange(0x10000), r.randrange(0x10000))])
    if k == 8:                                               # a far jump to another code segment (flat ones)
        l = label()
        return "jmp %s:%s\n%s:" % (r.choice(CODE_SEGMENTS), l, l)
    l, back = label(), label()                               # a far call (immediate, or m16:32 from memory) and its RETF
    sel = r.choice(CODE_SEGMENTS)
    if r.randrange(2):
        return "call %s:%s\n    jmp %s\n%s:\n    retf\n%s:" % (sel, l, back, l, back)
    at = data_offset(8)
    return ("mov dword ptr [ebx+%d], OFFSET %s\n    mov word ptr [ebx+%d], %s\n    call fword ptr [ebx+%d]\n    jmp %s\n%s:\n    retf\n%s:"
            % (at, l, at + 4, sel, at, back, l, back))

# ---- stage C: faults, each caught ----
def caught(body, vector, code):
    l, n = label(), check_number()
    return "TRY %s\n    %s\n    CATCH %s, %d, %d, %d" % (l, body, l, vector, code, n)

def stage_c():
    k = r.randrange(10)
    if k == 0:
        return "xor edx, edx\n    xor ecx, ecx\n    " + caught("div ecx", 0, -1)
    if k == 1:
        # (DAA and LMSW AX as bytes: they are outside the instruction set, and so outside HASM's)
        return caught(r.choice(["ud2", "DB 27h                        ; DAA", "DB 0Fh, 01h, 0F0h             ; LMSW AX"]), 6, -1)
    if k == 2:                                               # a null selector's use
        held["fs"] = "0"
        return "xor eax, eax\n    mov fs, ax\n    " + caught("mov eax, fs:[0]", 13, 0)
    if k == 3:                                               # past a limit (a dword across SMALL0's last byte)
        held["fs"] = "SMALL0"
        return "mov ax, SMALL0\n    mov fs, ax\n    " + caught("mov eax, fs:[0%Xh]" % r.choice([0xFFD, 0xFFE, 0xFFF, 0x1000]), 13, 0)
    if k == 4:                                               # a write to a read-only segment
        held["gs"] = "RO0"
        return "mov ax, RO0\n    mov gs, ax\n    " + caught("mov gs:[ebx], eax", 13, 0)
    if k == 5:                                               # not present; past the GDT
        if r.randrange(2):
            return "mov ax, NP0\n    " + caught("mov fs, ax", 11, 0x50)
        sel = r.randrange(0x88, 0x400) & ~3
        return "mov ax, 0%Xh\n    " % (sel | r.randrange(4)) + caught("mov fs, ax", 13, sel)
    if k == 6:
        v = r.randrange(0x30, 0x100)
        return caught("int 0%Xh" % v, v, -1)
    if k == 7:
        return caught("int3", 3, -1)
    if k == 8:
        return "mov al, 7Fh\n    add al, 1\n    " + caught("into", 4, -1)
    # REP STOSD into SMALL0's end (upward: a POPF may have set DF): faults at the element past the limit
    start = 0x1000 - 4 * r.randrange(1, 8)
    return ("cld\n    mov ax, SMALL0\n    mov es, ax\n    mov edi, 0%Xh\n    mov ecx, %d\n    " % (start, r.randrange(9, 16))
            + caught("rep stosd", 13, 0) + "\n    mov ax, DATA0\n    mov es, ax")

# ---- stage D: where an external interrupt lands ----
def stage_d():
    k = r.randrange(3)
    if k == 0 and HLT and not debug_state["tf"]:
        return "hlt"                                         # (IF is on: INTR or NMI wakes it; never while stepping)
    if k <= 1:                                               # a long string move: interrupted between elements
        return ("cld\n    mov esi, OFFSET rs_data\n    mov edi, OFFSET rs_buffer\n    mov ecx, %d\n    rep movsb\n    mov edi, 0%Xh"
                % (r.randrange(100, 700), r.getrandbits(32)))
    return plain()

# ---- stage E: paging ----
WINDOW, FRAMES, PAGES, FRAME_COUNT = 0x500000, 0x600000, 8, 4
ROUTINE = 0x80                                               # each frame's routine (a crossing dword writes bytes 0-1)
window = [k % FRAME_COUNT for k in range(PAGES)]             # window page k -> frame index, or None (not present)
window[PAGES - 1] = None

def pte(page):                                               # the PTE's address of window page k
    return "PT + %d" % (((WINDOW >> 12) + page) * 4)

def stage_e():
    k = r.randrange(9)
    page = r.randrange(PAGES)
    offset = r.randrange(0x100, 0xFF0) & ~3                  # (clear of the routine at 80h and of a crossing dword's bytes)
    reg = r.choice(["eax", "ecx", "edx", "esi", "edi"])
    address = "0%Xh" % (WINDOW + 0x1000 * page + offset)
    if k <= 1 or (k <= 4 and window[page] is None):          # a load or a store, or the fault of a not-present page
        store = r.randrange(2)
        body = ("mov dword ptr [%s], %s" % (address, reg)) if store else ("mov %s, [%s]" % (reg, address))
        return caught(body, 14, 2 if store else 0) if window[page] is None else body
    if k == 2:                                               # a remap: the PTE written, then INVLPG or a CR3 reload
        window[page] = None if r.randrange(5) == 0 else r.randrange(FRAME_COUNT)
        value = "0" if window[page] is None else "0%Xh" % (FRAMES + 0x1000 * window[page] + 7)
        flush = r.choice(["invlpg [0%Xh]" % (WINDOW + 0x1000 * page), "mov eax, PD\n    mov cr3, eax"])
        return "mov dword ptr [%s], %s\n    %s" % (pte(page), value, flush)
    if k == 3:                                               # a dword across two window pages
        nxt = (page + 1) % PAGES
        if page == PAGES - 1:
            return plain()
        address = "0%Xh" % (WINDOW + 0x1000 * page + 0xFFE)
        faults = window[page] is None or window[nxt] is None
        store = r.randrange(2)
        body = ("mov dword ptr [%s], %s" % (address, reg)) if store else ("mov %s, [%s]" % (reg, address))
        return caught(body, 14, 2 if store else 0) if faults else body
    if k <= 6:                                               # a call into a frame's routine through the window
        if window[page] is None:
            return caught("mov eax, 0%Xh\n    call eax" % (WINDOW + 0x1000 * page + ROUTINE), 14, 0)
        return "mov eax, 0%Xh\n    call eax" % (WINDOW + 0x1000 * page + ROUTINE)
    if k == 7:                                               # a routine's immediate patched through an alias, then called
        if window[page] is None:
            return plain()
        aliases = [j for j in range(PAGES) if window[j] == window[page]]
        other = r.choice(aliases)
        return ("mov dword ptr [0%Xh], 0%Xh\n    mov eax, 0%Xh\n    call eax"
                % (WINDOW + 0x1000 * page + ROUTINE + 1, r.getrandbits(32), WINDOW + 0x1000 * other + ROUTINE))
    return "invlpg [0%Xh]" % (WINDOW + 0x1000 * page)

# ---- debug: breakpoints and single-stepping ----
debug_state = {"tf": False, "dr7": {}}                       # TF on; DR7's enabled breakpoints: n -> (R/W, LEN code)
pending_labels = []                                          # [label, instructions to go]: instruction breakpoints' targets

def dr7_value():
    value = 0x300 if debug_state["dr7"] else 0               # (LE, GE: exact reporting)
    for n, (rw, length) in debug_state["dr7"].items():
        value |= 1 << (2 * n) | rw << (16 + 4 * n) | length << (18 + 4 * n)
    return "mov eax, 0%Xh\n    mov dr7, eax" % value

def stage_debug():
    k = r.randrange(8)
    n = r.randrange(4)
    if k <= 2:                                               # a data breakpoint on rs_data
        size = r.choice([1, 2, 4])
        debug_state["dr7"][n] = (r.choice([1, 3]), {1: 0, 2: 1, 4: 3}[size])
        return "mov eax, OFFSET rs_data + %d\n    mov dr%d, eax\n    %s" % (data_offset(size), n, dr7_value())
    if k <= 4:                                               # an instruction breakpoint a few instructions on
        l = label()
        pending_labels.append([l, r.randrange(1, 8)])
        debug_state["dr7"][n] = (0, 0)
        return "mov eax, OFFSET %s\n    mov dr%d, eax\n    %s" % (l, n, dr7_value())
    if k <= 6:                                               # a TF region starts or ends
        debug_state["tf"] = not debug_state["tf"]
        return "pushfd\n    %s dword ptr [esp], %s\n    popfd" % (("or", "100h") if debug_state["tf"] else ("and", "NOT 100h"))
    debug_state["dr7"].clear()
    return dr7_value()

def one():
    pools = [stage_a, stage_b, stage_c][:min(LEVEL, 2) + 1]
    if DEBUG and r.randrange(6) == 0:
        return stage_debug()
    if r.randrange(3) == 0:
        return plain()
    if LEVEL >= 4 and r.randrange(3) == 0:
        return stage_e()
    if LEVEL >= 3 and r.randrange(5) == 0:
        return stage_d()
    return r.choice(pools)()

if LEVEL == 0:                                               # (stage A: no LTR, far jump or segment load)
    print('LIB_FLAT = 1')
print('    INCLUDE "testlib.inc"\n')
print("tests:")
if LEVEL >= 3:                                               # NMI and 20h-2Fh: count and return
    for v in [2] + list(range(0x20, 0x30)):
        print("    SET_GATE %d, rs_interrupt" % v)
if DEBUG:                                                    # #DB: count, DR6 cleared
    print("    SET_GATE 1, rs_debug")
if LEVEL >= 4:                                               # identity tables for 16 MB, the window, the routines
    print("PD EQU 300000h\nPT EQU 301000h")
    print("    mov edi, PD\n    mov ecx, 1024\n    xor eax, eax\n    cld\n    rep stosd")
    for k in range(4):
        print("    mov dword ptr [PD + %d], PT + %d" % (4 * k, 0x1000 * k + 7))
    print("    mov edi, PT\n    mov eax, 7\n    mov ecx, 4096\n%s:\n    stosd\n    add eax, 1000h\n    loop %s" % ("rs_tables", "rs_tables"))
    for page in range(PAGES):
        value = "0" if window[page] is None else "0%Xh" % (FRAMES + 0x1000 * window[page] + 7)
        print("    mov dword ptr [%s], %s" % (pte(page), value))
    for f in range(FRAME_COUNT):                             # MOV EAX, imm32 (B8 imm32), RET (C3): EAX = 0C0DE0000h + f
        imm = 0xC0DE0000 + f
        print("    mov dword ptr [0%Xh], 0%Xh\n    mov dword ptr [0%Xh], 0%Xh" % (FRAMES + 0x1000 * f + ROUTINE, 0xB8 | (imm & 0xFFFFFF) << 8,
                                                                       FRAMES + 0x1000 * f + ROUTINE + 4, 0xC300 | imm >> 24))
    print("    mov eax, PD\n    mov cr3, eax\n    mov eax, cr0\n    or eax, 80000000h\n    mov cr0, eax")
print("    mov ebx, OFFSET rs_data")
for name in DATA:
    print("    mov %s, 0%Xh" % (name, r.getrandbits(32)))
if LEVEL >= 3:
    print("    sti")
for _ in range(count):
    for pending in pending_labels:
        pending[1] -= 1
    for pending in [p for p in pending_labels if p[1] <= 0]:
        print("%s:" % pending[0])                            # (an instruction's first byte: between items)
        pending_labels.remove(pending)
    print("    " + one())
for pending in pending_labels:
    print("%s:" % pending[0])
if DEBUG:                                                    # TF and DR7 off, the #DB count compared through ESI
    print("    pushfd\n    and dword ptr [esp], NOT 100h\n    popfd\n    xor eax, eax\n    mov dr7, eax")
    print("    mov esi, [rs_debugs]")
if LEVEL >= 1:
    print("    mov ax, DATA0\n    mov ds, ax\n    mov es, ax\n    mov fs, ax\n    mov gs, ax\n    mov ss, ax")
print("    PASS")
print("rs_interrupt:")
print("    push eax                      ; (the first instruction leaves ECX alone)")
print("    inc dword ptr ss:[rs_interrupts]")
print("    pop eax")
print("    iret")
if DEBUG:                                                    # #DB: counted, DR6 cleared (TF stays as the program set it)
    print("rs_debug:")
    print("    push eax                      ; (the first instruction leaves ECX alone)")
    print("    inc dword ptr ss:[rs_debugs]")
    print("    xor eax, eax")
    print("    mov dr6, eax")
    print("    pop eax")
    print("    iret")
print("    .DATA\n    ALIGN 16\nrs_data DB 256 DUP (0)\nrs_interrupts DD 0\nrs_buffer DB 1024 DUP (0)")
if DEBUG:
    print("rs_debugs DD 0")
print("    .CODE")
