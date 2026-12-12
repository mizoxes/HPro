; tb/core/descriptors.asm: M6c2b's descriptor and gate checks against the model at every retirement
; (`make core_system`, 8 buses), through HSoC's testlib (its IDT's gates to one handler that records the event
; and IRETs to the armed label). A data segment's load: not present (#NP), past the GDT, TI set, execute-only
; code, a system descriptor, an RPL above the DPL (#GP(selector)); by MOV, POP (ESP kept) and LFS (its register
; kept; its offset outside DOWN0, read before the descriptor's check). SS's: null (#GP(0)), read-only, an RPL
; or DPL not CPL, code, not present (#SS). CS's by a far JMP, CALL (nothing pushed), RETF and IRET (ESP kept):
; null, data, 16-bit code, a gate, an RPL above CPL; IRET's EFLAGS past SS's limit (its read before the
; descriptor's check). LTR's: null, data, a busy TSS. A gate: not present (#NP(vector * 8 + 2)), not a gate
; (#GP), past the IDT's limit, its handler's selector data, null or not present; an exception's delivery
; through such a gate (#UD's: benign, so its fault is delivered in turn, EXT set in the code); some of them
; again through a GDT not 4-aligned (each descriptor in the assist's long form, checked there). Beside them,
; what passes: a conforming code segment's and a ring 2 data segment's loads, SS from SMALL0, a far JMP to
; CONF0.
        INCLUDE "testlib.inc"
tests:
        ; data segments
        TRY d0
        mov ax, NP0
        mov fs, ax
        CATCH d0, 11, NP0, 1
        TRY d1
        mov ax, 88h
        mov fs, ax
        CATCH d1, 13, 88h, 2
        TRY d2
        mov ax, 8Bh
        mov fs, ax
        CATCH d2, 13, 88h, 3
        TRY d3
        mov ax, DATA0 OR 4
        mov fs, ax
        CATCH d3, 13, DATA0 OR 4, 4
        TRY d4
        mov ax, XO0
        mov fs, ax
        CATCH d4, 13, XO0, 5
        TRY d5
        mov ax, TSSSEL
        mov gs, ax
        CATCH d5, 13, TSSSEL, 6
        TRY d6
        mov ax, DATA0 OR 3
        mov es, ax
        CATCH d6, 13, DATA0, 7
        mov ax, CONF0
        mov fs, ax
        mov ax, DATA2
        mov fs, ax
        mov ax, DATA0
        mov fs, ax
        push NP0
        TRY d7
        pop gs
        CATCH d7, 11, NP0, 8
        add esp, 4
        mov dword ptr [far_pointer], 1234h
        mov word ptr [far_pointer + 4], NP0
        mov ecx, 5
        TRY d8
        lfs ecx, fword ptr [far_pointer]
        CATCH d8, 11, NP0, 9
        cmp ecx, 5
        CHECK e, 10
        mov ax, DOWN0                          ; LFS's offset outside DOWN0 (its selector inside): the offset's
        mov gs, ax                             ; #GP(0) before the selector's #NP (the model reads both first)
        mov word ptr gs:[1002h], NP0
        TRY d9
        lfs ecx, fword ptr gs:[0FFEh]
        CATCH d9, 13, 0, 44
        ; SS
        TRY s0
        xor eax, eax
        mov ss, ax
        CATCH s0, 13, 0, 11
        TRY s1
        mov ax, RO0
        mov ss, ax
        CATCH s1, 13, RO0, 12
        TRY s2
        mov ax, DATA2
        mov ss, ax
        CATCH s2, 13, DATA2 AND 0FFFCh, 13
        TRY s3
        mov ax, DATA0 OR 1
        mov ss, ax
        CATCH s3, 13, DATA0, 14
        TRY s4
        mov ax, CODE0
        mov ss, ax
        CATCH s4, 13, CODE0, 15
        TRY s5
        mov ax, NP0
        mov ss, ax
        CATCH s5, 12, NP0, 16
        mov ax, SMALL0
        mov ss, ax
        mov ax, DATA0
        mov ss, ax
        ; CS: far JMP, CALL, RETF, IRET
        TRY c0
        jmp 0:c_bad
        CATCH c0, 13, 0, 17
        TRY c1
        jmp DATA0:c_bad
        CATCH c1, 13, DATA0, 18
        TRY c2
        jmp CODE16:c_bad
        CATCH c2, 13, CODE16, 19
        TRY c3
        jmp GATE0:c_bad
        CATCH c3, 13, GATE0, 20
        TRY c4
        jmp (CODE0 OR 3):c_bad
        CATCH c4, 13, CODE0, 21
        mov ebx, esp
        TRY c5
        call DATA0:c_bad
        CATCH c5, 13, DATA0, 22
        cmp esp, ebx
        CHECK e, 23
        push DATA0
        push OFFSET c_bad
        TRY c6
        retf
        CATCH c6, 13, DATA0, 24
        add esp, 8
        pushfd
        push CODE16
        push OFFSET c_bad
        TRY c7
        iretd
        CATCH c7, 13, CODE16, 25
        add esp, 12
        cmp esp, ebx
        CHECK e, 26
        mov ax, STACK0LIM                      ; IRET's EFLAGS past SS's limit (its CS bad too): #SS(0) first
        mov ss, ax
        mov esp, 80000h - 8
        mov dword ptr [esp], OFFSET c_bad
        mov dword ptr [esp + 4], DATA0
        TRY c8
        iretd
        CATCH c8, 12, 0, 45
        mov ax, DATA0
        mov ss, ax
        mov esp, ebx
        jmp CONF0:c_conforming
c_bad:
        FAIL 27
c_conforming:
        jmp CODE0:c_back
c_back:
        ; LTR
        TRY t0
        xor eax, eax
        ltr ax
        CATCH t0, 13, 0, 28
        TRY t1
        mov ax, DATA0
        ltr ax
        CATCH t1, 13, DATA0, 29
        TRY t2
        mov ax, TSSSEL
        ltr ax
        CATCH t2, 13, TSSSEL, 30
        ; gates: INT n's (software: no EXT)
        and byte ptr [idt + 40h * 8 + 5], 7Fh  ; gate 40h not present
        TRY g0
        int 40h
        CATCH g0, 11, 40h * 8 + 2, 31
        mov byte ptr [idt + 41h * 8 + 5], 0E0h ; gate 41h of type 0
        TRY g1
        int 41h
        CATCH g1, 13, 41h * 8 + 2, 32
        mov word ptr [idt + 42h * 8 + 2], DATA0   ; gate 42h's handler data
        TRY g2
        int 42h
        CATCH g2, 13, DATA0, 33
        mov word ptr [idt + 43h * 8 + 2], 0    ; ... null
        TRY g3
        int 43h
        CATCH g3, 13, 0, 34
        and byte ptr [gdt + CODE1M + 5], 7Fh   ; ... CODE1M not present
        mov word ptr [idt + 44h * 8 + 2], CODE1M
        TRY g4
        int 44h
        CATCH g4, 11, CODE1M, 35
        or byte ptr [gdt + CODE1M + 5], 80h
        mov word ptr [idt_pointer], 3FFh       ; the IDT's limit below gate 80h
        lidt fword ptr [idt_pointer]
        TRY g5
        int 80h
        CATCH g5, 13, 80h * 8 + 2, 36
        mov word ptr [idt_pointer], 7FFh
        lidt fword ptr [idt_pointer]
        ; an exception's (#UD's) delivery through a bad gate: its fault delivered in turn, EXT set
        and byte ptr [idt + 6 * 8 + 5], 7Fh
        TRY u0
        ud2
        CATCH u0, 11, 6 * 8 + 3, 37
        or byte ptr [idt + 6 * 8 + 5], 80h
        mov word ptr [idt + 6 * 8 + 2], DATA0
        TRY u1
        ud2
        CATCH u1, 13, DATA0 OR 1, 38
        mov word ptr [idt + 6 * 8 + 2], CODE0
        TRY u2
        ud2
        CATCH u2, 6, -1, 39
        ; the same through a GDT not 4-aligned: each descriptor in the assist's long form, checked there
        mov esi, OFFSET gdt
        mov edi, 30002h
        mov ecx, gdt_end - gdt
        cld
        rep movsb
        mov dword ptr [far_pointer + 2], 30002h
        mov word ptr [far_pointer], gdt_end - gdt - 1
        lgdt fword ptr [far_pointer]
        TRY a0
        mov ax, NP0
        mov fs, ax
        CATCH a0, 11, NP0, 40
        TRY a1
        mov ax, 88h
        mov gs, ax
        CATCH a1, 13, 88h, 41
        TRY a2
        jmp DATA0:c_bad
        CATCH a2, 13, DATA0, 42
        TRY a3
        int 40h
        CATCH a3, 11, 40h * 8 + 2, 43
        mov ax, DATA0
        mov fs, ax
        jmp CONF0:a_conforming
a_conforming:
        jmp CODE0:a_back
a_back:
        lgdt fword ptr [gdt_pointer]
        PASS

        .DATA
far_pointer DD 0
        DW 0
