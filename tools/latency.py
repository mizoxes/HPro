#!/usr/bin/env python3
"""latency.py: each instruction's latency on the core against the Pentium Pro's (D3, D21: no instruction
slower). An instruction's latency is measured as a dependency chain of it, run on tb/core with the fastest
bus, warm: a chain run twice in a loop less once (its second pass: the code in the code cache, as Agner's
figures are, M4d1), with 3N links less with N, over 2N (what the program does around the chain cancels). The Pentium Pro's latencies are Agner Fog's (~/hcore/docs/ref/p6-timings-agner.txt, the load's
from his manual); where his row is blank or missing, the chain of the instruction's micro-ops, by the counts in
Intel's Optimization Manual (242816-003, Appendix C: XADD r, r 4, CMPXCHG r, r microcoded). The string
instructions are throughput, a link setting its pointers (and count) first: without REP, the P6 decodes one a
clock (MOVS, CMPS two, by its sequencer); with REP, Agner's micro-op counts at its three a clock, REP MOVS ca. 6n, REP STOS ca. 5n, REP LODS 10+6n, REP(N)E SCAS 12+7n, REP(N)E CMPS 12+9n, and from
64 elements with the pointers aligned by 8 his fast strings (pentopt, 26.3): REP MOVSD 215+2n, REP STOSD
185+1.5n.

The branches (M4) are throughput, once predicted: copies of a body in a loop run long enough to train the
predictor, timed in steady state: the clocks of 2R iterations less those of R, with 3K copies less with K (the
first iteration's training cancels), over the 2K copies' R iterations.
Agner gives each taken JMP, Jcc, CALL and RET 2 clocks (his reciprocal throughput: the P6 takes one a clock
on port 1 and fetches a taken branch's target a clock after it); a Jcc not taken, J(E)CXZ not taken: 1 (a
port 1 micro-op); LOOP's 11 micro-ops at three a clock.

The predictor's training (TRAINED) is counted in flushes (redirects at retirement), in the run of a body that its
row names (the run's flushes less the run before's): a copy may cost no more than its row allows (none but where
it mispredicts by design; with 3K copies less with K), and the run no more than that over the loop alone (3K
copies less none: a flush a run, not a copy; fewer can be, the copies changing the history the loop's own branch
meets): a taken Jcc's fourth run (its first gives it a BTB entry, so the gshare history takes it from its
second; the third's first copies meet the history still filling with them, sixteen conditionals long, and learn
it there), and a RET after a decode turn (fetch went on past the turning JMP and turned at a trained CALL: the
return stack is put back). And no flush of a trained program refetches (its redirects are branches': each
resteered fetch when it executed).

usage: latency.py HASM VCORE WORKDIR   (exit 1 when an instruction is slower than on the Pentium Pro, or a
trained run flushes more than allowed, or refetches)
Each milestone adds its instructions to CASES.
"""
import re, subprocess, sys

hasm, vcore, work = sys.argv[1:4]

# name, the prologue, one link of the chain, the instructions in a link, the Pentium Pro's clocks an instruction
# a GDT at 3100h (its pointer over the null descriptor) with a flat data descriptor, 8, loaded into ES, a flat
# code one, 10h (accessed), loaded into CS (a far CALL pushes it), and an available TSS, 18h; EBX at a word holding 8, after a far pointer's offset (0) and before LSS's (1F00h, 8)
SEGMENTS = ("mov dword ptr [3108h], 0000FFFFh\n    mov dword ptr [310Ch], 00CF9300h\n"
            "    mov dword ptr [3110h], 0000FFFFh\n    mov dword ptr [3114h], 00CF9B00h\n"
            "    mov dword ptr [3118h], 67h\n    mov dword ptr [311Ch], 8900h\n    mov word ptr [3100h], 1Fh\n"
            "    mov dword ptr [3102h], 3100h\n    lgdt fword ptr [3100h]\n    mov ax, 8\n    mov es, ax\n"
            "    mov ebx, 3204h\n    mov dword ptr [ebx - 4], 0\n    mov dword ptr [ebx], 8\n"
            "    mov dword ptr [ebx + 8], 1F00h\n    mov dword ptr [ebx + 12], 8\n    jmp 10h:segments_set\nsegments_set:")
# SEGMENTS, and an IDT at 3400h whose interrupt gates go through 10h to a handler that returns (INT 3, INT 20h, INTO's
# 4) or returns past UD2 (6)
def gate(vector, handler, access="8E00h", selector="10h"):
    at = 0x3400 + 8 * vector
    return ("    mov eax, OFFSET %s\n    mov word ptr [0%Xh], ax\n    mov word ptr [0%Xh], %s\n"
            "    mov word ptr [0%Xh], %s\n    shr eax, 16\n    mov word ptr [0%Xh], ax\n"
            % (handler, at, at + 2, selector, at + 4, access, at + 6))
EVENTS = (SEGMENTS + "\n    jmp events_set\nevent_return:\n    iret\nevent_skip:\n    add dword ptr [esp], 2\n"
          "    iret\nevents_set:\n" + gate(3, "event_return") + gate(4, "event_return") + gate(6, "event_skip")
          + gate(0x20, "event_return") + "    mov word ptr [3300h], 7FFh\n    mov dword ptr [3302h], 3400h\n"
          "    lidt fword ptr [3300h]")
# SEGMENTS, with ring 3's flat code and data, 23h and 2Bh, a TSS at 3600h, 30h, in TR (ring 0's stack at
# `esp0`), and the IDT's gates (DPL 3) 21h to a handler that returns by IRET (23h to the same at ring 3, in 23h's
# code: no ring change), 22h to one that drops its frame and
# returns by RET (to a CALL of `outer`, the RETF to ring 3 whose INT 22h comes back: ring 0's stack at `esp0`
# then the CALL's return address; DS and ES ring 3's, which the RETF keeps); `ring3` adds the IRET to ring 3, its
# segments loaded
def rings(esp0, ring3):
    return (SEGMENTS + "\n    mov dword ptr [3120h], 0000FFFFh\n    mov dword ptr [3124h], 00CFFB00h\n"
            "    mov dword ptr [3128h], 0000FFFFh\n    mov dword ptr [312Ch], 00CFF300h\n"
            "    mov dword ptr [3130h], 36000067h\n    mov dword ptr [3134h], 00008900h\n    mov word ptr [3100h], 37h\n"
            "    lgdt fword ptr [3100h]\n    mov ax, 30h\n    ltr ax\n    mov dword ptr [3604h], %s\n"
            "    mov dword ptr [3608h], 8\n    jmp rings_set\nring0_return:\n    iretd\nring0_resume:\n"
            "    add esp, 20\n    ret\nouter:\n    push 2Bh\n    push 1C00h\n    push 23h\n    push OFFSET ring3_stub\n"
            "    retf\nring3_stub:\n    int 22h\nrings_set:\n" % esp0
            + gate(0x21, "ring0_return", "0EE00h") + gate(0x22, "ring0_resume", "0EE00h")
            + gate(0x23, "ring0_return", "0EE00h", "23h")
            + "    mov word ptr [3300h], 7FFh\n    mov dword ptr [3302h], 3400h\n    lidt fword ptr [3300h]"
            + ("\n    push 2Bh\n    push 1FF0h\n    push 0002h\n    push 23h\n    push OFFSET ring3_go\n    iretd\n"
               "ring3_go:" if ring3 else "")
            + "\n    mov ax, 2Bh\n    mov ds, ax\n    mov es, ax")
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
    ("cli",              "",                                              "cli",                        1, 3),
    ("cli; sti",         "",                                              "cli\n    sti",              2, (3 + 17 / 3) / 2),
    ("pushfd; popfd",    "",                                              "pushfd\n    popfd",         2, (16 / 3 + 17 / 3) / 2),
    ("pushfw; popfw",    "",                                              "pushfw\n    popfw",         2, (16 / 3 + 17 / 3) / 2),
    # M6a: the system registers, where no source times the Pentium Pro the i486 data book's clocks (step4_plan.md)
    ("mov cr0,r",        "mov eax, cr0",                                  "mov cr0, eax",               1, 4),
    ("cr0 read, write",     "",                                          "mov eax, cr0\n    mov cr0, eax", 2, 4),
    ("cr3 write, read",     "mov eax, cr3",                              "mov cr3, eax\n    mov eax, cr3", 2, 4),
    ("cr2 write, read",     "",                                          "mov cr2, eax\n    mov eax, cr2", 2, 4),
    ("clts",             "",                                              "clts",                       1, 7),
    ("sgdt; lgdt",       "mov ebx, 3000h\n    sgdt fword ptr [ebx]",      "sgdt fword ptr [ebx]\n    lgdt fword ptr [ebx]", 2, 11),
    ("sidt; lidt",       "mov ebx, 3000h\n    sidt fword ptr [ebx]",      "sidt fword ptr [ebx]\n    lidt fword ptr [ebx]", 2, 11),
    ("lgdt; sgdt m",     "mov ebx, 3000h\n    sgdt fword ptr [ebx]",      "lgdt fword ptr [ebx]\n    sgdt fword ptr [ebx]", 2, 11),
    ("wbinvd",           "",                                              "wbinvd",                     1, 5),
    ("invd",             "",                                              "invd",                       1, 4),
    # M6b: the segment loads (a GDT with a flat data descriptor, 8, loaded once, its accessed bit set), Agner's
    # micro-op counts at three a clock and his MOV Sreg, r latency of 5; ES, so nothing in the body waits for it
    # (PUSH SS's selector, not ES's: a chain of POP ES's selector through the store queue into the next PUSH ES
    # would time the store's forwarding, the P6's too, not the instructions)
    ("mov sreg,r",       SEGMENTS,                                        "mov es, ax",                 1, 8 / 3),
    ("mov sreg,r; r,sreg", SEGMENTS,                                      "mov es, ax\n    mov ax, es", 2, (5 + 1) / 2),
    ("mov sreg,m",       SEGMENTS,                                        "mov es, word ptr [ebx]",     1, 8 / 3),
    ("push sreg; pop sreg", SEGMENTS,                                     "push ss\n    pop es",        2, (4 / 3 + 3) / 2),
    ("les r,m",          SEGMENTS,                                        "les ecx, fword ptr [ebx - 4]", 1, 11 / 3),
    ("lss esp,m",        SEGMENTS,                                        "lss esp, fword ptr [ebx + 8]", 1, 11 / 3),
    # (no P6 figures but INTO's: the i486 book's, INT n 44 and IRET 20; an event's delivery INT n's, step4_plan.md
    # M6c; the handler's ADD m, i 3)
    ("int n; iret",      EVENTS,                                          "int 20h",                    2, (44 + 20) / 2),
    ("int 3; iret",      EVENTS,                                          "int3",                       2, (44 + 20) / 2),
    ("into",             "",                                              "into",                       1, 5),
    ("into taken; iret", EVENTS,                                          "mov al, 7Fh\n    add al, 1\n    into",
                                                                                                        4, (2 + 46 + 20) / 4),
    ("#UD; iret",        EVENTS,                                          "ud2",                        3, (44 + 3 + 20) / 3),
    # the ring changes (the i486 book's: INT n to an inner level 71, IRET to an outer 36, RETF to an outer 33;
    # Agner's RETF row doesn't tell them; the CALL's 2, PUSH's 1, ADD's 1, RET's 2: step4_plan.md M6c4)
    ("int n in; iret out", rings("1E00h", True),                          "int 21h",                    2, (71 + 36) / 2),
    ("int n; iret ring 3", rings("1E00h", True),                          "int 23h",                    2, (44 + 20) / 2),
    ("retf out; int in", rings("1FECh", False),                           "call outer",                 9,
                                                                                    (2 + 4 + 33 + 71 + 1 + 2) / 9),
    # (no P6 figures: the i486 book's; but LTR's busy bit is a locked read-modify-write, whose P6 cost Agner gives
    # as more than a hundred clocks, as XCHG m, r's: step4_plan.md M6b4. Its TSS made available again by a store)
    ("lar r,r",          SEGMENTS + "\n    mov ecx, 8",                     "lar eax, ecx",               1, 10),
    ("lsl r,r",          SEGMENTS + "\n    mov ecx, 8",                     "lsl eax, ecx",               1, 10),
    ("verr r",           SEGMENTS + "\n    mov ecx, 8",                     "verr cx",                    1, 10),
    ("verw r",           SEGMENTS + "\n    mov ecx, 8",                     "verw cx",                    1, 10),
    ("arpl r,r",         "mov edx, 3",                                    "arpl ax, dx",                1, 9),
    ("str r",            "",                                              "str eax",                    1, 2),
    ("ltr r",            SEGMENTS + "\n    mov edx, 18h",                   "mov byte ptr [311Dh], 89h\n    ltr dx", 2, (1 + 100) / 2),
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
    # ENTER with a level, at Agner's ca. 18 + 4L micro-ops on p01 (on two ports), LEAVE at 1 (HPro: 3L + 4)
    ("enter i,1; leave", "mov ebp, 1800h", "db 0C8h, 8, 0, 1\n    leave",  2, 6),
    ("enter i,3; leave", "mov ebp, 1800h", "db 0C8h, 8, 0, 3\n    leave",  2, 8),
    ("enter i,20; leave", "mov ebp, 1800h", "db 0C8h, 8, 0, 20\n    leave", 2, 25),
    ("enter i,31; leave", "mov ebp, 1800h", "db 0C8h, 8, 0, 31\n    leave", 2, 36),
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
    # M5a1: the x87's moves (FXCH 0 on the P6: a micro-op at no port; FLD ST(i) and FSTP ST(i) 1 each)
    ("fchs",             "fninit\n    fld1",                             "fchs",                       1, 2),
    ("fabs; fchs",       "fninit\n    fld1",                             "fabs\n    fchs",             2, 1.5),
    ("fld st; fstp st(1)", "fninit\n    fld1",                           "fld st(0)\n    fstp st(1)",  2, 1),
    ("fchs; 2 fxch",     "fninit\n    fld1\n    fld1",                  "fchs\n    fxch st(1)\n    fxch st(1)", 3, 2 / 3),
    # M5a2: through memory, FST forwarded to FLD, as MOV m,r to MOV r,m (the P6's 2 each)
    ("fstp m32; fld m32", "fninit\n    fld1\n    mov ebx, 1100h",     "fstp dword ptr [ebx]\n    fld dword ptr [ebx]", 2, 2),
    ("fstp m64; fld m64", "fninit\n    fld1\n    mov ebx, 1100h",     "fstp qword ptr [ebx]\n    fld qword ptr [ebx]", 2, 2),
    # M5a3: m80 the same way. Agner gives no latency for FSTP m80 (p0 2, p3 2, p4 2) or FLD m80 (p0 2, p2 2): their
    # chain, by those micro-ops, is m64's pair (4) with a p0 micro-op before the store data (the piece made), the
    # second piece a clock behind the first (one p4, one p2) and a p0 micro-op after the loads (the value joined)
    ("fstp m80; fld m80", "fninit\n    fld1\n    mov ebx, 1100h",     "fstp tbyte ptr [ebx]\n    fld tbyte ptr [ebx]", 2, (4 + 1 + 1 + 1) / 2),
    # M5b2: the adder (Agner's FADD, FSUB, FSUBR: 3; FCHS 2), a chain through ST(0); the memory operand loaded
    # beside it
    ("fadd st,st(1)",    "fninit\n    fld1\n    fld1",                  "fadd st, st(1)",             1, 3),
    ("fsubr st,st(1)",   "fninit\n    fld1\n    fld1",                  "fsubr st, st(1)",            1, 3),
    ("fadd st(1),st",    "fninit\n    fld1\n    fld1",                  "fadd st(1), st\n    fxch st(1)", 2, 1.5),
    ("fadd m32",         "fninit\n    fld1\n    mov ebx, 1100h\n    mov dword ptr [ebx], 3F800000h",
                                                                           "fadd dword ptr [ebx]",       1, 3),
    ("fsub m64",         "fninit\n    fld1\n    mov ebx, 1100h\n    mov dword ptr [ebx+4], 3FF00000h",
                                                                           "fsub qword ptr [ebx]",       1, 3),
    ("fadd; fchs",       "fninit\n    fld1\n    fld1",                  "fadd st, st(1)\n    fchs",   2, 2.5),
    # M5b3: the compares (Agner's FCOM, FTST 1, no register written: throughput, one a clock); with FNSTSW AX
    # the chain is through EAX (FNSTSW merges AX into it: Agner's 7; AND 1), FCOM beside it
    ("fcom st(1)",       "fninit\n    fld1\n    fldz",                  "fcom st(1)",                 1, 1),
    ("fcom; fnstsw ax",  "fninit\n    fld1\n    fldz",                  "fcom st(1)\n    fnstsw ax\n    and eax, 0", 3, 8 / 3),
    # M5b3b: the integers (Agner's FIST 5 and FILD 5, the pair forwarded through memory; FIADD and the like
    # through ST(0) the add's 3, the operand loaded beside; FICOM's 6 micro-ops retired at 3 a clock: 2)
    ("fistp m16; fild m16", "fninit\n    fld1\n    mov ebx, 1100h",   "fistp word ptr [ebx]\n    fild word ptr [ebx]",   2, 5),
    ("fistp m32; fild m32", "fninit\n    fld1\n    mov ebx, 1100h",   "fistp dword ptr [ebx]\n    fild dword ptr [ebx]", 2, 5),
    ("fistp m64; fild m64", "fninit\n    fld1\n    mov ebx, 1100h",   "fistp qword ptr [ebx]\n    fild qword ptr [ebx]", 2, 5),
    ("fiadd m32",        "fninit\n    fld1\n    mov ebx, 1100h\n    mov dword ptr [ebx], 1",
                                                                           "fiadd dword ptr [ebx]",      1, 3),
    ("fisubr m16",       "fninit\n    fld1\n    mov ebx, 1100h\n    mov dword ptr [ebx], 1",
                                                                           "fisubr word ptr [ebx]",      1, 3),
    ("ficom m32",        "fninit\n    fld1\n    mov ebx, 1100h\n    mov dword ptr [ebx], 1",
                                                                           "ficom dword ptr [ebx]",      1, 2),
    # M5b4: the multiplier (Agner's FMUL 5; FIMUL's chain through ST(0) the multiply's, its operand loaded
    # beside), and the adder after it (5 + 3)
    ("fmul st,st(1)",    "fninit\n    fld1\n    fld1",                  "fmul st, st(1)",             1, 5),
    ("fmul m64",         "fninit\n    fld1\n    mov ebx, 1100h\n    mov dword ptr [ebx+4], 3FF00000h",
                                                                           "fmul qword ptr [ebx]",       1, 5),
    ("fimul m16",        "fninit\n    fld1\n    mov ebx, 1100h\n    mov dword ptr [ebx], 1",
                                                                           "fimul word ptr [ebx]",       1, 5),
    ("fmul; fadd",       "fninit\n    fld1\n    fld1",                  "fmul st, st(1)\n    fadd st, st(1)", 2, 4),
    ("fmul; fchs",       "fninit\n    fld1\n    fld1",                  "fmul st, st(1)\n    fchs",   2, 3.5),
    # M5c: the divider (Agner's FDIV 38 at 64 bits, 32 at 53, 18 at 24 (footnote h); FSQRT 69), a chain through
    # ST(0) divided by pi; a divisor of 1.0 (a power of 2: the P6's 9, its divider's early out)
    ("fdiv pc 64",       "fninit\n    fldpi\n    fld1",                  "fdiv st, st(1)",             1, 38),
    ("fdiv pc 53",       "fninit\n    mov ebx, 1100h\n    mov dword ptr [ebx], 027Fh\n    fldcw word ptr [ebx]\n    fldpi\n    fld1",
                                                                           "fdiv st, st(1)",             1, 32),
    ("fdiv pc 24",       "fninit\n    mov ebx, 1100h\n    mov dword ptr [ebx], 007Fh\n    fldcw word ptr [ebx]\n    fldpi\n    fld1",
                                                                           "fdiv st, st(1)",             1, 18),
    ("fdiv m64",         "fninit\n    fld1\n    mov ebx, 1100h\n    mov dword ptr [ebx], 54442D18h\n    mov dword ptr [ebx+4], 400921FBh",
                                                                           "fdiv qword ptr [ebx]",       1, 38),
    ("fdiv by 1.0",      "fninit\n    fld1\n    fldpi",                  "fdiv st, st(1)",             1, 9),
    ("fsqrt",            "fninit\n    fldpi",                             "fsqrt",                      1, 69),
    # FPREM and FPREM1 (step4_plan.md M5d2): micro-ops at three a clock below D 0 (no quotient bits), else the
    # divide that makes their D + 1 bits (18, 32, 38 by the bits), and the add that keeps D
    ("fprem D < 0",      "fninit\n    fldpi\n    fld1",                  "fprem",                      1, 7.7),
    # FRNDINT, FSCALE, FXTRACT (M5d2b): their micro-ops at three a clock (FXTRACT's chain with FSTP ST(0)'s one)
    ("frndint",          "fninit\n    fldpi",                             "frndint",                    1, 10),
    ("fscale",           "fninit\n    fldlg2\n    fldpi",                "fscale",                     1, 18.7),
    ("fxtract + fstp",   "fninit\n    fldpi",                             "fxtract\n    fstp st(0)",   1, 5.33),
    ("fprem1 D < 0",     "fninit\n    fldpi\n    fld1",                  "fprem1",                     1, 11),
    # FSIN, FCOS, FSINCOS (M5d3a): the Pentium Pro's by operand (step4_plan.md M5d3: zero 22, FSINCOS's 29; any
    # other operand 82), chains of the general ones through their results
    ("fsin 0",           "fninit\n    fldz",                              "fsin",                       1, 22),
    ("fsin",             "fninit\n    fld1",                              "fsin",                       1, 82),
    ("fcos 0 + fsub",    "fninit\n    fldz",                              "fcos\n    fsub st, st(0)",   1, 22 + 3),
    ("fcos",             "fninit\n    fld1",                              "fcos",                       1, 82),
    ("fsincos 0 + fstp", "fninit\n    fldz",                              "fsincos\n    fstp st(0)",    1, 29),
    ("fsincos + fstp",   "fninit\n    fld1",                              "fsincos\n    fstp st(0)",    1, 82),
    # FPTAN (M5d3b): zero 13, any other operand 82; its tangent chained through the pushed 1.0 popped
    ("fptan 0 + fstp",   "fninit\n    fldz",                              "fptan\n    fstp st(0)",      1, 13),
    ("fptan + fstp",     "fninit\n    fld1",                              "fptan\n    fstp st(0)",      1, 82),
    # FPATAN (M5d3c): 44 for every operand; its chain through ST(1), the divisor 1.0 pushed again before each (a
    # zero's chain stays 0: the unit's special)
    ("fpatan 0 + fld",   "fninit\n    fldz",                              "fld1\n    fpatan",             1, 44),
    ("fpatan + fld",     "fninit\n    fld1",                              "fld1\n    fpatan",             1, 44),
    # F2XM1 (M5d3d): 66 for every operand; its chain through ST(0) (from log10 2: in (0, 1), 2^x - 1 below x)
    ("f2xm1 0",          "fninit\n    fldz",                              "f2xm1",                      1, 66),
    ("f2xm1",            "fninit\n    fldlg2",                            "f2xm1",                      1, 66),
    # FYL2X, FYL2XP1 (M5d3d): 103 and 98 for every operand; their chain through ST(1), x pushed again before each
    # (y log2 1 is 0 and y log2(1 + 0) too: the unit's specials)
    ("fyl2x 1 + fld",    "fninit\n    fldpi",                             "fld1\n    fyl2x",              1, 103),
    ("fyl2x + fld",      "fninit\n    fldpi",                             "fldpi\n    fyl2x",             1, 103),
    ("fyl2xp1 0 + fld",  "fninit\n    fldpi",                             "fldz\n    fyl2xp1",            1, 98),
    ("fyl2xp1 + fld",    "fninit\n    fldpi",                             "fldlg2\n    fyl2xp1",          1, 98),
    # the images (M5d4): FNSAVE's 141 micro-ops and FRSTOR's 72 at three a clock; FNSTENV and FLDENV, which Agner
    # leaves out, held to them (their work is FNSAVE's and FRSTOR's, less the registers); and the 16-bit forms
    ("fnsave",           "fninit\n    mov ebx, 1100h",                    "fnsave [ebx]",               1, 47),
    ("frstor",           "fninit\n    mov ebx, 1100h\n    fldpi\n    fnsave [ebx]", "frstor [ebx]",     1, 24),
    ("fnstenv",          "fninit\n    mov ebx, 1100h",                    "fnstenv [ebx]",              1, 47),
    ("fldenv",           "fninit\n    mov ebx, 1100h\n    fnstenv [ebx]", "fldenv [ebx]",              1, 24),
    ("fnsave; frstor",   "fninit\n    mov ebx, 1100h\n    fldpi",        "fnsave [ebx]\n    frstor [ebx]", 2, (47 + 24) / 2),
    ("fnsavew; frstorw", "fninit\n    mov ebx, 1100h\n    fldpi",        "fnsavew [ebx]\n    frstorw [ebx]", 2, (47 + 24) / 2),
    ("fnstenvw; fldenvw", "fninit\n    mov ebx, 1100h",                  "fnstenvw [ebx]\n    fldenvw [ebx]", 2, (47 + 24) / 2),
    # FBLD and FBSTP (M5d2c): their micro-ops at three a clock (FBLD's 38, FBSTP's 165; FSTP ST(0)'s one), and
    # their chain through memory
    ("fbld + fstp",      "fninit\n    mov ebx, 1100h\n    fldpi\n    fbstp tbyte ptr [ebx]",
                                                                           "fbld tbyte ptr [ebx]\n    fstp st(0)", 1, 13),
    ("fbstp + fld",      "fninit\n    mov ebx, 1100h\n    fldpi",          "fld st(0)\n    fbstp tbyte ptr [ebx]", 1, 55.3),
    ("fbstp m80; fbld m80", "fninit\n    mov ebx, 1100h\n    fldpi",      "fbstp tbyte ptr [ebx]\n    fbld tbyte ptr [ebx]", 2, (55 + 12.7) / 2),
    ("fprem D 20 + fadd", "fninit\n    mov ebx, 1100h\n    mov dword ptr [ebx], 200000h\n    mov dword ptr [ebx+4], 0\n    fild qword ptr [ebx]\n    fldpi\n    fild qword ptr [ebx]",
                                                                           "fprem\n    fadd st, st(2)", 1, 21),
    ("fprem1 D 20 + fadd", "fninit\n    mov ebx, 1100h\n    mov dword ptr [ebx], 200000h\n    mov dword ptr [ebx+4], 0\n    fild qword ptr [ebx]\n    fldpi\n    fild qword ptr [ebx]",
                                                                           "fprem1\n    fadd st, st(2)", 1, 21),
    ("fprem D 61 + fadd", "fninit\n    mov ebx, 1100h\n    mov dword ptr [ebx], 0\n    mov dword ptr [ebx+4], 40000000h\n    fild qword ptr [ebx]\n    fldpi\n    fild qword ptr [ebx]",
                                                                           "fprem\n    fadd st, st(2)", 1, 41),
    ("fprem1 D 61 + fadd", "fninit\n    mov ebx, 1100h\n    mov dword ptr [ebx], 0\n    mov dword ptr [ebx+4], 40000000h\n    fild qword ptr [ebx]\n    fldpi\n    fild qword ptr [ebx]",
                                                                           "fprem1\n    fadd st, st(2)", 1, 41),
]
N = 64

# name, the prologue, the body of copy i (its label its own: b{i}), the instructions in a copy, the Pentium Pro's
# clocks an instruction. The loop counts in EBP and leaves ZF clear; f: is a RET, fr: a RETF. A taken branch's copy
# is 8 bytes, two a block: the BTB keeps a block's branches in one set of four ways (fetch reads them at once). The
# far transfers' (Agner's: JMP far 22 micro-ops, CALL far 33, RETF 26) stay in flat code, 10h: no refetch
PAD = "db " + ", ".join(["0CCh"] * 6)
BRANCHES = [
    ("jmp short",        "",                   "jmp short b{i}\n    %s\nb{i}:" % PAD,                1, 2),
    ("jnz taken",        "",                   "jnz b{i}\n    %s\nb{i}:" % PAD,                      1, 2),
    ("jz not taken",     "",                   "jz b{i}\nb{i}:",                                      1, 1),
    ("jmp r",            "",                   "mov ecx, OFFSET b{i}\n    jmp ecx\n    db 0CCh\nb{i}:", 2, 1),
    ("call; ret",        "",                   "call f",                                              2, 2),
    ("call r; ret",      "mov ecx, OFFSET f",  "call ecx",                                            2, 2),
    ("loop taken",       "mov ecx, 0FFFFFFFh", "loop b{i}\n    %s\nb{i}:" % PAD,                     1, 11 / 3),
    ("jecxz not taken",  "mov ecx, 1",         "jecxz b{i}\nb{i}:",                                   1, 1),
    ("jmp far",          SEGMENTS,             "jmp 10h:b{i}\n    db 0CCh\nb{i}:",                      1, 22 / 3),
    ("call far; retf",   SEGMENTS,             "call 10h:fr",                                         2, (33 + 26) / 6),
    ("call m16:32; retf", SEGMENTS + "\n    mov dword ptr [ebx + 16], OFFSET fr\n    mov dword ptr [ebx + 20], 10h",
                                               "call fword ptr [ebx + 16]",                           2, (33 + 26) / 6),
    ("jmp m16:32",       SEGMENTS,             "mov dword ptr [ebx + 24], OFFSET b{i}\n    mov dword ptr [ebx + 28], 10h\n"
                                               "    jmp fword ptr [ebx + 24]\n    db 0CCh\nb{i}:",     3, (1 + 1 + 22 / 3) / 3),
]
ITERATIONS, K = 32, 6

# name, a line at each run's start, the body of copy i (its parts: each part's copies in turn), its routine (after
# the loop), the run checked, the flushes a copy allowed. g: is a RET past four blocks of NOPs (fetch meets no RET
# before a decode redirect); every copy's CALL is trained (committed) before the first turn. A JNZ by history goes
# one way in a run, the other in the next (EBX flipped at each run's start, 0 or all ones): its own counter can't
# follow it, gshare's history can (the copies before it in the run went its way). A JMP r alternating goes to a
# RET in one run and to a CALL in the next, the BTB's target always the other: a flush a copy, and the resteer
# puts the return stack back (fetch went on into g, a push without its pop; or popped at the RET, and pushed at
# the next copy's CALL over the entry, which the resteer takes from commit's copy: the multiply in the target's
# chain lets the copy's CALL commit first, as a call long before a branch has). Checked once the loop's own JNZ has
# a full history of its own
TRAINED = [
    ("jnz taken, run 4",   "", ["jnz b{i}\n    %s\nb{i}:" % PAD], "", 4, 0),
    ("ret after a turn",   "", ["call c{i}", "call h{i}"], "ALIGN 16\nh{i}: jmp short q{i}\nc{i}: call g\nq{i}: ret", 1, 0),
    ("jnz by history",     "not ebx", ["test ebx, 1\n    jnz b{i}\n    DB 6 DUP (90h)\nb{i}:"], "", 12, 0),
    ("jmp r alternating",  "not ebx", ["call a{i}"],
     "a{i}: imul eax, ebx, 1\n    and eax, d{i} - c{i}\n    add eax, c{i}\n    jmp eax\nc{i}: call g\n    ret\nd{i}: ret",
     20, 1),
]

def branch_run(name, prologue, parts, copies, iterations, routine="", head=""):
    """the clocks, the flushes and the refetching flushes of the loop's run"""
    path = "%s/branch" % work
    with open(path + ".asm", "w") as f:
        f.write("_start:\n    mov eax, 0\n    mov esp, 1FF0h\n")
        if prologue:
            f.write("    %s\n" % prologue)
        f.write("    mov ebp, %d\n    or ebp, ebp\ntop:\n" % iterations)
        if head:
            f.write("    %s\n" % head)
        for body in parts:
            for i in range(copies):
                f.write("    %s\n" % body.format(i=i))
        f.write("    dec ebp\n    jnz top\n    jmp $\nf:  ret\nfr: retf\ng:\n    DB 64 DUP (90h)\n    ret\n")
        for i in range(copies if routine else 0):
            f.write("%s\n" % routine.format(i=i))
    subprocess.run([hasm, path + ".asm", "-o", path + ".bin"], check=True)
    run = subprocess.run([vcore, path + ".bin", "0"], capture_output=True, text=True)
    found = re.search(r"passed \(\d+ instructions, (\d+) clocks, (\d+) flushes, (\d+) refetching", run.stdout)
    if not found:
        sys.exit("latency: %s failed on the core:\n%s%s" % (name, run.stdout, run.stderr))
    return int(found.group(1)), int(found.group(2)), int(found.group(3))

def clocks(name, prologue, link, length, passes):
    """the clocks of a chain of `length` links run `passes` times in a loop (counted in memory: POPAD writes
    every register)"""
    path = "%s/chain" % work
    with open(path + ".asm", "w") as f:
        f.write("_start:\n    mov eax, 0\n    mov esp, 1FF0h\n")
        if prologue:
            f.write("    %s\n" % prologue)
        f.write("    mov dword ptr [1F00h], %d\ntop:\n" % passes)
        for _ in range(length):
            f.write("    %s\n" % link)
        f.write("    dec dword ptr [1F00h]\n    jnz top\n    jmp $\n")
    subprocess.run([hasm, path + ".asm", "-o", path + ".bin"], check=True)
    run = subprocess.run([vcore, path + ".bin", "0"], capture_output=True, text=True)
    found = re.search(r"passed \(\d+ instructions, (\d+) clocks", run.stdout)
    if not found:
        sys.exit("latency: %s failed on the core:\n%s%s" % (name, run.stdout, run.stderr))
    return int(found.group(1))

slower = flushing = 0
print("%-18s %8s %12s" % ("instruction", "HPro", "Pentium Pro"))
for name, prologue, link, instructions, p6 in CASES:
    warm = lambda length: clocks(name, prologue, link, length, 2) - clocks(name, prologue, link, length, 1)
    each = (warm(3 * N) - warm(N)) / (2 * N * instructions)
    over = each > p6 + 0.05
    slower += over
    print("%-18s %8.2f %12g%s" % (name, each, p6, "   SLOWER" if over else ""))
for name, prologue, body, instructions, p6 in BRANCHES:
    clocks_of = lambda copies, iterations: branch_run(name, prologue, [body], copies, iterations)[0]
    each = ((clocks_of(3 * K, 2 * ITERATIONS) - clocks_of(3 * K, ITERATIONS))
            - (clocks_of(K, 2 * ITERATIONS) - clocks_of(K, ITERATIONS))) / (2 * K * ITERATIONS * instructions)
    over = each > p6 + 0.05
    slower += over
    print("%-18s %8.2f %12g%s" % (name, each, p6, "   SLOWER" if over else ""))
print("%-18s %8s %8s %8s %10s" % ("trained", "a copy", "a run", "allowed", "refetching"))
for name, head, parts, routine, checked, allowed in TRAINED:
    run_at = lambda copies, iterations: (branch_run(name, "mov ebx, 0", parts, copies, iterations, routine, head)
                                         if iterations else (0, 0, 0))
    run_of = lambda copies: run_at(copies, checked)[1] - run_at(copies, checked - 1)[1]
    each, run = (run_of(3 * K) - run_of(K)) / (2 * K), run_of(3 * K) - run_of(0)
    refetching = run_at(3 * K, checked)[2]
    wrong = each > allowed or run > allowed * 3 * K or refetching > 0
    flushing += wrong
    print("%-18s %8.2f %8d %8d %10d%s" % (name, each, run, allowed, refetching, "   FLUSHES" if wrong else ""))
if slower or flushing:
    sys.exit("latency: %d instructions slower than on the Pentium Pro, %d trained runs flushing" % (slower, flushing))
print("latency: no instruction slower than on the Pentium Pro, no trained run flushing more than allowed")
