; tb/core/faults.asm: M6c2a's access checks against the model at every retirement (`make core_system`, 8 buses),
; through HSoC's testlib (its IDT's gates to one handler that records the event and IRETs to the armed label):
; #GP(0) for a null segment's read and write, past SMALL0's limit by a byte, a word, a dword and an eight-byte
; x87 load (one not 4-aligned: the fault before the assist), a byte within a null segment's zero limit, across
; 4 G in a flat segment, below and past DOWN0's expand-down range (and its top without B), a write to RO0 by
; each store form with ZF set, which each would clear (MOV, a read-modify-write, INC, XADD, CMPXCHG, SETcc, POP
; m, FST), a write through a readable CS, a read and a write through an execute-only one (XO0); #SS(0) for a read past
; STACK0LIM's limit, by MOV, POP and LEAVE. The bench compares every register and the flags after each
; delivery, so an instruction that wrote anything before its fault shows. Beside them, what passes: the bytes
; just inside each limit, and POP m through ESP (its address formed with ESP after the pop).
        INCLUDE "testlib.inc"
tests:
        mov ebx, 2000h
        mov ecx, 5
        ; a null segment
        xor eax, eax
        mov fs, ax
        TRY n0
        mov eax, fs:[0]
        CATCH n0, 13, 0, 1
        TRY n2
        mov al, fs:[0]                         ; (within a zero limit: the null check alone)
        CATCH n2, 13, 0, 30
        xor eax, eax
        mov es, ax
        TRY n1
        mov es:[ebx], eax
        CATCH n1, 13, 0, 2
        mov ax, DATA0
        mov es, ax
        ; SMALL0's limit (0FFFh): the last byte, word and dword inside it pass; one byte more faults
        mov ax, SMALL0
        mov fs, ax
        mov eax, fs:[0FFCh]
        mov ax, fs:[0FFEh]
        mov al, fs:[0FFFh]
        TRY s0
        mov eax, fs:[0FFDh]
        CATCH s0, 13, 0, 3
        TRY s1
        mov ax, fs:[0FFFh]
        CATCH s1, 13, 0, 4
        TRY s2
        mov al, fs:[1000h]
        CATCH s2, 13, 0, 5
        TRY s3
        mov fs:[0FFEh], eax
        CATCH s3, 13, 0, 6
        fld qword ptr fs:[0FF8h]
        fstp st(0)
        TRY s4
        fld qword ptr fs:[0FF9h]               ; (not 4-aligned: the fault, not the assist)
        CATCH s4, 13, 0, 7
        ; a flat segment's dword across 4 G
        TRY f0
        mov eax, ds:[0FFFFFFFEh]
        CATCH f0, 13, 0, 8
        ; DOWN0 (expand-down, B: offsets 1000h to 0FFFFFFFFh)
        mov ax, DOWN0
        mov gs, ax
        mov eax, gs:[1000h]
        mov gs:[0FFFFFFFCh], eax
        TRY d0
        mov eax, gs:[0FFFh]
        CATCH d0, 13, 0, 9
        TRY d1
        mov gs:[0FFEh], ax
        CATCH d1, 13, 0, 10
        TRY d2
        mov eax, gs:[0FFFFFFFDh]
        CATCH d2, 13, 0, 11
        and byte ptr [gdt + DOWN0 + 6], 0BFh   ; DOWN0 without B: its top 0FFFFh
        mov ax, DOWN0
        mov gs, ax
        mov eax, gs:[0FFFCh]
        TRY d3
        mov eax, gs:[0FFFDh]
        CATCH d3, 13, 0, 31
        or byte ptr [gdt + DOWN0 + 6], 40h
        ; RO0: every store form faults, writing nothing (the flags and registers as before)
        mov ax, RO0
        mov gs, ax
        mov eax, gs:[ebx]
        cmp eax, eax                           ; (ZF set: each operation would clear it)
        TRY r0
        mov gs:[ebx], eax
        CATCH r0, 13, 0, 12
        mov eax, 7
        cmp eax, eax
        TRY r1
        add gs:[ebx], eax
        CATCH r1, 13, 0, 13
        cmp eax, eax
        TRY r2
        inc dword ptr gs:[ebx]
        CATCH r2, 13, 0, 14
        cmp eax, eax
        TRY r3
        xadd gs:[ebx], ecx
        CATCH r3, 13, 0, 15
        cmp eax, eax
        TRY r4
        cmpxchg gs:[ebx], ecx
        CATCH r4, 13, 0, 16
        TRY r5
        setz byte ptr gs:[ebx]
        CATCH r5, 13, 0, 17
        push 1234h
        TRY r6
        pop dword ptr gs:[ebx]
        CATCH r6, 13, 0, 18
        add esp, 4
        fld1
        TRY r7
        fst qword ptr gs:[ebx]
        CATCH r7, 13, 0, 19
        fstp st(0)
        cmp ecx, 5
        CHECK e, 20
        ; POP m through ESP: its address with ESP after the pop
        push 1
        push 2
        pop dword ptr [esp]
        pop eax
        cmp eax, 2
        CHECK e, 21
        push 3
        push 4
        pop dword ptr [esp + 4]                ; (the 4 over the slot above the 3)
        pop eax
        cmp eax, 3
        CHECK e, 22
        cmp dword ptr [esp], 4
        CHECK e, 22
        ; an execute-only CS: a read and a write through it fault
        TRY x2
        mov cs:[ebx], eax                      ; (readable code: still never written)
        CATCH x2, 13, 0, 32
        jmp XO0:in_xo
in_xo:
        TRY x0
        mov eax, cs:[ebx]
        CATCH x0, 13, 0, 23
        TRY x1
        mov cs:[ebx], eax
        CATCH x1, 13, 0, 24
        jmp CODE0:out_xo
out_xo:
        ; #SS(0): STACK0LIM's limit (7FFFFh), its frame's room below 80000h
        mov ax, STACK0LIM
        mov ss, ax
        mov esp, 80000h
        mov eax, [esp - 4]
        TRY t0
        mov eax, [esp]
        CATCH t0, 12, 0, 25
        TRY t1
        pop eax
        CATCH t1, 12, 0, 26
        mov ebp, 80000h
        TRY t2
        leave
        CATCH t2, 12, 0, 27
        cmp esp, 80000h
        CHECK e, 28
        TRY t3
        mov eax, [ebp + 2]
        CATCH t3, 12, 0, 29
        mov ax, DATA0
        mov ss, ax
        mov esp, STACK0_TOP
        PASS
