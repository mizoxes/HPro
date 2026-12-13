; tb/core/multiple_stores.asm: M6c3b's instructions that store several times, and the eight-byte accesses,
; against the model at every retirement (`make core_system`, 8 buses), through HSoC's testlib. HSoC's D84: a
; fault keeps the stores before it (the model writes dword by dword, or word by word), the registers and the
; x87 state restored. Across SMALL0's limit: FST and FISTP m64 (the low dword written, nothing popped), FSTP
; m80 and FBSTP (the significand written, the word faulting; and the significand split by the limit), SGDT
; (the limit's word written), FNSTENV and FNSAVE (the words before the limit written, the control word not
; masked, the x87 not initialized; with eight registers, the limit at each of a pair's five dwords, and the
; 16-bit image's). And the model reads and writes an eight-byte access as two dwords, each checked: at offset
; FFFFFFFCh of a 4 G segment it wraps to offset 0 and passes, both ways; a dword at FFFFFFFEh does not. A store its own unmasked exception suppresses is not checked (FST m32 and m64 with OE,
; FBSTP with IE): no fault past the limit, its address in each retire slot. FLD and FILD m64 with their
; second dword past the limit fault.
        INCLUDE "testlib.inc"
tests:
        mov ax, SMALL0
        mov es, ax
        mov dword ptr es:[0FF8h], 0
        mov dword ptr es:[0FFCh], 0
        fninit
        fld1
        fldpi                                  ; (ST(0) pi, ST(1) 1)
        ; FST m64: its low dword at FFCh written, its high dword past the limit
        TRY q0
        fst qword ptr es:[0FFCh]
        CATCH q0, 13, 0, 1
        cmp dword ptr es:[0FFCh], 54442D18h    ; (pi's double, low dword)
        CHECK e, 2
        ; FISTP m64: the same, nothing popped
        mov dword ptr es:[0FFCh], 0
        TRY q1
        fistp qword ptr es:[0FFCh]
        CATCH q1, 13, 0, 3
        cmp dword ptr es:[0FFCh], 3
        CHECK e, 4
        fstsw ax
        and ax, 3800h                          ; (TOP: still 6, the two pushed)
        cmp ax, 3000h
        CHECK e, 5
        ; FSTP m80: the significand at FF8h written, the sign and exponent's word past the limit
        TRY t0
        fstp tbyte ptr es:[0FF8h]
        CATCH t0, 13, 0, 6
        cmp dword ptr es:[0FFCh], 0C90FDAA2h   ; (pi's significand, high dword)
        CHECK e, 7
        ; ... at FFCh: the significand's low dword written, its high dword past the limit
        mov dword ptr es:[0FFCh], 0
        TRY t1
        fstp tbyte ptr es:[0FFCh]
        CATCH t1, 13, 0, 8
        cmp dword ptr es:[0FFCh], 2168C235h    ; (pi's significand, low dword)
        CHECK e, 9
        ; FBSTP: the eight digit bytes at FF8h written, the sign's word past the limit
        mov dword ptr es:[0FF8h], 0
        mov dword ptr es:[0FFCh], 0
        fstp st(0)
        fild dword ptr [twelve]
        TRY b0
        fbstp tbyte ptr es:[0FF8h]
        CATCH b0, 13, 0, 10
        cmp dword ptr es:[0FF8h], 12h
        CHECK e, 11
        fstp st(0)
        ; SGDT: the limit's word at FFCh written, the base past the limit
        mov dword ptr es:[0FFCh], 0
        TRY g0
        sgdt fword ptr es:[0FFEh]
        CATCH g0, 13, 0, 12
        cmp word ptr es:[0FFEh], gdt_end - gdt - 1
        CHECK e, 13
        ; FNSTENV across the limit: its first four words written, the exceptions not masked
        fninit
        fldcw word ptr [control]
        mov dword ptr es:[0FF0h], 0
        TRY e0
        fnstenv es:[0FF0h]
        CATCH e0, 13, 0, 14
        cmp word ptr es:[0FF0h], 0372h
        CHECK e, 15
        fnstcw word ptr [stored_control]
        cmp word ptr [stored_control], 0372h
        CHECK e, 16
        ; FNSAVE across the limit: the words before it written, the x87 not initialized
        fld1
        TRY s0
        fnsave es:[0FC0h]
        CATCH s0, 13, 0, 17
        cmp word ptr es:[0FC0h], 0372h
        CHECK e, 18
        fnstcw word ptr [stored_control]
        cmp word ptr [stored_control], 0372h
        CHECK e, 19
        fld1
        fcompp                                 ; (ST(0) still 1)
        fnstsw ax
        sahf
        CHECK e, 20
        ; FNSAVE with eight registers, the limit at each of a register pair's five dwords (ST(4) and ST(5)'s,
        ; at 68: the image at FB8h, its dword at 72 the first past the limit, then down by 4 to FA8h, its dword
        ; at 88), then ST(6)'s first; the 16-bit image's (ST(2) and ST(3)'s, at 34: from FDEh down to FCEh),
        ; each image's kept dwords compared in memory at the end; the 16-bit FNSTENV's words before the limit
        mov esi, 0FB8h
        mov ebx, 30
s_next: fninit
        fldpi
        fldl2t
        fldl2e
        fldlg2
        fldln2
        fld1
        fldpi
        fchs
        fld1
        fchs
        TRY s1
        fnsave es:[esi]
        CATCH s1, 13, 0, ebx
        inc ebx
        sub esi, 4
        cmp esi, 0FA4h
        jae s_next
        mov esi, 0FDEh
s_word: fninit
        fldpi
        fldl2t
        fldl2e
        fldlg2
        fldln2
        fld1
        fldpi
        fchs
        fld1
        fchs
        TRY s2
        DB 66h
        fnsave es:[esi]
        CATCH s2, 13, 0, ebx
        inc ebx
        sub esi, 4
        cmp esi, 0FCEh
        jae s_word
        fninit
        TRY e1
        DB 66h
        fnstenv es:[0FF6h]
        CATCH e1, 13, 0, 50
        cmp word ptr es:[0FFAh], 0FFFFh          ; (the tag word: all empty)
        CHECK e, 51
        ; eight bytes at FFFFFFFCh of a 4 G segment based at 100000h (GATE0's slot made one): two dwords, the
        ; second wrapping to offset 0, both pass; a dword at FFFFFFFEh across 4 G faults
        mov dword ptr [gdt + GATE0], 0000FFFFh
        mov dword ptr [gdt + GATE0 + 4], 00CF9210h
        mov ax, GATE0
        mov fs, ax
        mov dword ptr fs:[0FFFFFFFCh], 0
        mov dword ptr fs:[0], 3FF00000h        ; (1.0's double, high dword)
        fninit
        fld qword ptr fs:[0FFFFFFFCh]
        fld1
        fcompp
        fnstsw ax
        sahf
        CHECK e, 21
        fldpi
        fstp qword ptr fs:[0FFFFFFFCh]
        cmp dword ptr fs:[0], 400921FBh        ; (pi's double, high dword)
        CHECK e, 22
        TRY w0
        mov eax, fs:[0FFFFFFFEh]
        CATCH w0, 13, 0, 23
        ; a store its own unmasked exception suppresses (OE: FST m32 of 2^16384... past single's range) is never
        ; checked: no fault past the limit, nothing written, the exception pending (the model's)
        mov ax, SMALL0
        mov es, ax
        fninit
        fldcw word ptr [overflow_unmasked]
        fld tbyte ptr [huge]
        mov dword ptr es:[0FFCh], 0
        TRY o0
        fst dword ptr es:[0FFEh]
        fnstsw ax
        jmp o0_on
        CATCH o0, 13, 0, 52
o0_on:  test al, 08h                             ; (OE)
        CHECK nz, 53
        cmp dword ptr es:[0FFCh], 0
        CHECK e, 54
        fnclex                                   ; (#MF at the next waiting instruction is M6g's)
        TRY o1
        fst qword ptr es:[0FFCh]                 ; (its first dword within)
        fnstsw ax
        jmp o1_on
        CATCH o1, 13, 0, 55
o1_on:  cmp dword ptr es:[0FFCh], 0
        CHECK e, 56
        ; ... and one its conversion's unmasked IE suppresses, before its stores (FBSTP of 2^16383), wholly past
        ; the limit
        fnclex
        fldcw word ptr [invalid_unmasked]
        TRY o2
        fbstp tbyte ptr es:[1000h]
        fnstsw ax
        jmp o2_on
        CATCH o2, 13, 0, 57
o2_on:  test al, 01h                             ; (IE)
        CHECK nz, 58
        ; the suppressed FST m32 after DIV and none, one or two NOPs: its address in each retire slot, the last's
        ; fault waiting a clock for its data
        fnclex
        fldcw word ptr [overflow_unmasked]
        fld tbyte ptr [huge]
        fnclex
        xor edx, edx
        mov eax, 7
        mov ecx, 1
        TRY l0
        div ecx                                  ; (slow: what follows retires behind it, three a clock)
        fst dword ptr es:[0FFEh]
        jmp l0_on
        CATCH l0, 13, 0, 59
l0_on:
        fnclex
        xor edx, edx
        mov eax, 7
        mov ecx, 1
        TRY l1
        div ecx                                  ; (slow: what follows retires behind it, three a clock)
        nop
        fst dword ptr es:[0FFEh]
        jmp l1_on
        CATCH l1, 13, 0, 60
l1_on:
        fnclex
        xor edx, edx
        mov eax, 7
        mov ecx, 1
        TRY l2
        div ecx                                  ; (slow: what follows retires behind it, three a clock)
        nop
        nop
        fst dword ptr es:[0FFEh]
        jmp l2_on
        CATCH l2, 13, 0, 61
l2_on:
        fninit
        ; FLD and FILD m64 with their second dword past the limit: the load faults, nothing pushed
        TRY d0
        fld qword ptr es:[0FFCh]
        CATCH d0, 13, 0, 62
        TRY d1
        fild qword ptr es:[0FFCh]
        CATCH d1, 13, 0, 63
        fnstsw ax
        and ax, 3800h
        CHECK z, 64
        fninit
        mov ax, DATA0
        mov es, ax
        mov fs, ax
        PASS

        .DATA
twelve  DD 12
control DW 0372h
stored_control DW 0
overflow_unmasked DW 0377h
invalid_unmasked DW 037Eh
huge    DD 0, 80000000h
        DW 7FFEh
