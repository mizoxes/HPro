; x87_faults: M5d1's stack faults and unmasked exceptions (step4_plan.md M5d1) against the model at every
; retirement. Each stack fault (a read of an empty register, a push onto a full one) in every form: the
; arithmetic and compares, register and memory, FCHS, FSQRT, FTST, FLD ST(i), the constants, FLD and FILD of
; every size onto a full stack, FST(P) and FIST(P) of every size and FST(P) ST(i) of an empty ST(0), FXCH of
; one and of two empty registers, an m64 not 4-aligned among them; first with IM masked (the indefinite
; written, IE, SF, C1), then unmasked (the destination kept, no push or pop, no store). Then the units'
; unmasked responses: IE, ZE and DE keeping the destination (a load's DE not; DE beside an inexact result
; raising neither PE nor C1), OE and UE wrapping a
; register's result and keeping a store, PE changing nothing, FLDCW unmasking just before. The status word
; is stored after each case, and FNCLEX clears ES before any waiting instruction (#MF is M6's). Last, a
; push onto a full register that reads an empty one: the empty read's fault (C1 0).
    mov edi, 2000h                         ; the status words
    mov dword ptr [1100h], 037Fh           ; every exception masked
    mov dword ptr [1104h], 037Eh           ; IM unmasked
    mov dword ptr [1300h], 3FC00000h       ; 1.5 (m32)
    mov dword ptr [1308h], 0               ; 2.5 (m64)
    mov dword ptr [130Ch], 40040000h
    mov dword ptr [1310h], 7               ; 7 (m16, m32 integer)
    mov dword ptr [1314h], 0
    mov dword ptr [1318h], 0               ; an m80: 3
    mov dword ptr [131Ch], 0C0000000h
    mov dword ptr [1320h], 4000h
    mov ebp, 0                             ; 0: IM masked, 4: unmasked
each_mask:
    mov ebx, ebp                           ; a pass's stores 128 bytes apart
    shl ebx, 5
    fninit
    fldcw word ptr [1100h+ebp]

    ; reads of an empty register: the arithmetic, register and memory forms
    fld1
    fadd st, st(1)                         ; ST(1) empty
    fnstsw word ptr [edi]
    fnclex
    fld1
    fxch st(1)
    ffree st(0)
    faddp st(1), st                        ; ST(0) empty, popped
    fnstsw word ptr [edi+2]
    fnclex
    fninit
    fldcw word ptr [1100h+ebp]
    fadd dword ptr [1300h]                 ; ST(0) empty
    fnstsw word ptr [edi+4]
    fnclex
    fmul qword ptr [1308h]
    fnstsw word ptr [edi+6]
    fnclex
    fidiv word ptr [1310h]
    fnstsw word ptr [edi+8]
    fnclex
    fsub qword ptr [1309h]                 ; (an m64 not 4-aligned)
    fnstsw word ptr [edi+10]
    fnclex
    fninit
    fldcw word ptr [1100h+ebp]
    fld1
    fdivr st(1), st                        ; ST(1) empty: written
    fnstsw word ptr [edi+12]
    fnclex
    fsqrt
    fchs
    fnstsw word ptr [edi+14]
    fnclex
    fninit
    fldcw word ptr [1100h+ebp]
    fchs                                   ; ST(0) empty
    fnstsw word ptr [edi+16]
    fnclex
    fninit
    fldcw word ptr [1100h+ebp]
    fsqrt
    fnstsw word ptr [edi+18]
    fnclex

    ; the compares: the condition codes 111 (set with IM unmasked too)
    fninit
    fldcw word ptr [1100h+ebp]
    fld1
    fcom st(1)
    fnstsw word ptr [edi+20]
    fnclex
    fcomp st(2)                            ; popped (masked)
    fnstsw word ptr [edi+22]
    fnclex
    fninit
    fldcw word ptr [1100h+ebp]
    fld1
    fcompp                                 ; ST(1) empty: two pops (masked)
    fnstsw word ptr [edi+24]
    fnclex
    fninit
    fldcw word ptr [1100h+ebp]
    ftst
    fnstsw word ptr [edi+26]
    fnclex
    fucom st(3)
    fnstsw word ptr [edi+28]
    fnclex
    ficom dword ptr [1310h]
    fnstsw word ptr [edi+30]
    fnclex
    fcom qword ptr [1309h]
    fnstsw word ptr [edi+32]
    fnclex

    ; pushes onto a full stack (C1 set), and FLD ST(i) of an empty one
    fninit
    fldcw word ptr [1100h+ebp]
    fld1
    fld st(1)                              ; ST(1) empty
    fnstsw word ptr [edi+34]
    fnclex
    fninit
    fldcw word ptr [1100h+ebp]
    fldz
    fld1
    fldpi
    fldl2e
    fldl2t
    fldlg2
    fldln2
    fld1                                   ; the eighth
    fld1                                   ; full: overflow
    fnstsw word ptr [edi+36]
    fnclex
    fld dword ptr [1300h]
    fnstsw word ptr [edi+38]
    fnclex
    fld qword ptr [1308h]
    fnstsw word ptr [edi+40]
    fnclex
    fld qword ptr [1309h]
    fnstsw word ptr [edi+42]
    fnclex
    fld tbyte ptr [1318h]
    fnstsw word ptr [edi+44]
    fnclex
    fild word ptr [1310h]
    fnstsw word ptr [edi+46]
    fnclex
    fild dword ptr [1310h]
    fnstsw word ptr [edi+48]
    fnclex
    fild qword ptr [1310h]
    fnstsw word ptr [edi+50]
    fnclex
    fld st(3)
    fnstsw word ptr [edi+52]
    fnclex
    fstp tbyte ptr [ebx+1400h]             ; (the stack, as it is, into memory)
    fstp tbyte ptr [ebx+140Ah]
    fstp tbyte ptr [ebx+1414h]

    ; stores of an empty ST(0): the indefinite in each format (masked), or no store
    fninit
    fldcw word ptr [1100h+ebp]
    mov eax, 55555555h
    mov dword ptr [ebx+1500h], eax
    mov dword ptr [ebx+1504h], eax
    mov dword ptr [ebx+1508h], eax
    mov dword ptr [ebx+150Ch], eax
    mov dword ptr [ebx+1510h], eax
    mov dword ptr [ebx+1514h], eax
    mov dword ptr [ebx+1518h], eax
    mov dword ptr [ebx+151Ch], eax
    mov dword ptr [ebx+1520h], eax
    mov dword ptr [ebx+1524h], eax
    mov dword ptr [ebx+1528h], eax
    mov dword ptr [ebx+152Ch], eax
    mov dword ptr [ebx+1530h], eax
    fst dword ptr [ebx+1500h]
    fnstsw word ptr [edi+54]
    fnclex
    fst qword ptr [ebx+1504h]
    fnstsw word ptr [edi+56]
    fnclex
    fst qword ptr [ebx+150Dh]              ; (not 4-aligned)
    fnstsw word ptr [edi+58]
    fnclex
    fist word ptr [ebx+1516h]
    fnstsw word ptr [edi+60]
    fnclex
    fist dword ptr [ebx+1518h]
    fnstsw word ptr [edi+62]
    fnclex
    fld1
    fstp st(0)
    fistp qword ptr [ebx+151Ch]            ; popped (masked)
    fnstsw word ptr [edi+64]
    fnclex
    fninit
    fldcw word ptr [1100h+ebp]
    fstp tbyte ptr [ebx+1524h]
    fnstsw word ptr [edi+66]
    fnclex
    fninit
    fldcw word ptr [1100h+ebp]
    fstp dword ptr [ebx+1530h]
    fnstsw word ptr [edi+68]
    fnclex
    fld1
    fld1
    ffree st(0)
    fst st(1)                              ; ST(0) empty: ST(1) the indefinite, ST(0) still empty
    fnstsw word ptr [edi+70]
    fnclex
    fstp st(1)
    fnstsw word ptr [edi+72]
    fnclex

    ; FXCH with one empty register, and with two
    fninit
    fldcw word ptr [1100h+ebp]
    fld1
    fxch st(1)
    fnstsw word ptr [edi+74]
    fnclex
    fninit
    fldcw word ptr [1100h+ebp]
    fld1
    fxch st(2)
    fnclex
    fxch st(3)                             ; (masked: ST(0) now the indefinite)
    fnstsw word ptr [edi+76]
    fnclex
    fld1                                   ; (every register 1, then empty)
    fld1
    fld1
    fld1
    fld1
    fld1
    fld1
    fld1
    fninit
    fldcw word ptr [1100h+ebp]
    fxch st(5)                             ; both empty
    fnstsw word ptr [edi+78]
    fnclex
    fld1                                   ; on whatever the stack is now
    fadd st, st(0)
    fstp tbyte ptr [ebx+1540h]

    add edi, 80
    add ebp, 4
    cmp ebp, 8
    jnz each_mask

    ; the units' unmasked responses
    mov dword ptr [1600h], 037Eh           ; IM unmasked
    mov dword ptr [1604h], 037Bh           ; ZM
    mov dword ptr [1608h], 037Dh           ; DM
    mov dword ptr [160Ch], 0377h           ; OM
    mov dword ptr [1610h], 036Fh           ; UM
    mov dword ptr [1614h], 035Fh           ; PM
    mov dword ptr [1618h], 7F800001h       ; an SNaN (m32)
    mov dword ptr [161Ch], 1               ; a denormal (m32)
    mov dword ptr [1670h], 5               ; a denormal (m80)
    mov dword ptr [1674h], 0
    mov dword ptr [1678h], 0
    mov dword ptr [167Ch], 0B7Dh           ; DM, RC up
    mov dword ptr [1620h], 0               ; 2^16000 (m80)
    mov dword ptr [1624h], 80000000h
    mov dword ptr [1628h], 7E7Fh
    mov dword ptr [1630h], 0               ; 2^-16000 (m80)
    mov dword ptr [1634h], 80000000h
    mov dword ptr [1638h], 017Fh
    mov dword ptr [1640h], 55555555h
    mov dword ptr [1644h], 55555555h
    mov dword ptr [1648h], 55555555h
    fninit
    fld1
    fldz
    fldcw word ptr [1600h]                 ; IM: an SNaN operand, the destination kept
    fadd dword ptr [1618h]
    fnstsw word ptr [edi]
    fnclex
    fld dword ptr [1618h]                  ; no push
    fnstsw word ptr [edi+2]
    fnclex
    fldcw word ptr [1604h]                 ; ZM: 1 / 0, kept, not popped
    fdivp st(1), st
    fnstsw word ptr [edi+4]
    fnclex
    fldcw word ptr [1608h]                 ; DM: an operation's denormal kept; a load's loaded
    fadd dword ptr [161Ch]
    fnstsw word ptr [edi+6]
    fnclex
    fld dword ptr [161Ch]
    fnstsw word ptr [edi+8]
    fnclex
    fstp st(0)
    fldcw word ptr [160Ch]                 ; OM: a register wrapped (and popped), a store kept
    fld tbyte ptr [1620h]
    fld tbyte ptr [1620h]
    fmul st, st(1)
    fnstsw word ptr [edi+10]
    fnclex
    fst dword ptr [1640h]
    fnstsw word ptr [edi+12]
    fnclex
    fld tbyte ptr [1620h]
    fmulp st(1), st
    fnstsw word ptr [edi+14]
    fnclex
    fistp word ptr [1644h]                 ; (IE masked: the integer indefinite, popped)
    fnstsw word ptr [edi+16]
    fnclex
    fldcw word ptr [1610h]                 ; UM: wrapped up, a store kept
    fld tbyte ptr [1630h]
    fld tbyte ptr [1630h]
    fmul st, st(1)
    fnstsw word ptr [edi+18]
    fnclex
    fstp qword ptr [1640h]
    fnstsw word ptr [edi+20]
    fnclex
    fldcw word ptr [1614h]                 ; PM: stored, popped
    fldpi
    fstp dword ptr [1648h]
    fnstsw word ptr [edi+22]
    fnclex
    fldpi
    fld1
    faddp st(1), st
    fnstsw word ptr [edi+24]
    fnclex
    fldcw word ptr [1600h]                 ; IM: an integer out of range kept, a compare's codes set
    fld tbyte ptr [1620h]
    fistp word ptr [1644h]
    fnstsw word ptr [edi+26]
    fnclex
    fsqrt
    fchs
    fsqrt                                  ; the root of a negative: kept
    fnstsw word ptr [edi+28]
    fnclex
    fcomp dword ptr [1618h]                ; an SNaN: the codes set, not popped
    fnstsw word ptr [edi+30]
    fnclex
    fldcw word ptr [1608h]                 ; DM: a denormal beside an inexact result: kept with DE alone (its
    fninit                                 ; PE and C1 come after it, never raised)
    fldcw word ptr [1608h]
    fld tbyte ptr [1670h]                  ; a denormal (m80: its load raises none)
    fld1
    fadd st, st(1)
    fnstsw word ptr [edi+36]
    fnclex
    fdiv st, st(1)
    fnstsw word ptr [edi+38]
    fnclex
    fxch st(1)
    fsqrt
    fnstsw word ptr [edi+40]
    fnclex
    fldpi
    fadd dword ptr [161Ch]                 ; (an m32 denormal)
    fnstsw word ptr [edi+42]
    fnclex
    fninit
    fldcw word ptr [167Ch]                 ; DM and RC up: the sum would round up (C1), but it is never made
    fld tbyte ptr [1670h]
    fld1
    fadd st, st(1)
    fnstsw word ptr [edi+44]
    fnclex
    fldcw word ptr [1100h]                 ; masked again; then FLDCW in the clock of the fault
    fninit
    fld1
    fldz
    fldcw word ptr [1604h]
    fdiv st, st(0)                         ; 0 / 0: IE masked, ZM unmasked: the indefinite
    fnstsw word ptr [edi+32]
    fnclex
    fldcw word ptr [1600h]
    fdiv st, st(0)                         ; IE unmasked: kept
    fnstsw word ptr [edi+34]
    fnclex
    fldcw word ptr [1100h]
    fstp tbyte ptr [1650h]
    fstp tbyte ptr [165Ah]

    ; a push onto a full register that reads an empty one (FLD ST(i), FXTRACT, FPTAN, FSINCOS): the empty
    ; read's fault, C1 0 (the host's)
    mov ecx, 4
both_faults:
    fninit
    fld1
    fld1
    fld1
    fld1
    fld1
    fld1
    fld1
    fld1
    ffree st(4)
    ffree st(0)
    cmp ecx, 4
    jne not_fld
    fld st(4)
    jmp both_done
not_fld:
    cmp ecx, 3
    jne not_fxtract
    fxtract
    jmp both_done
not_fxtract:
    cmp ecx, 2
    jne not_fptan
    fptan
    jmp both_done
not_fptan:
    fsincos
both_done:
    fnstsw ax
    mov word ptr [edi+100h+2*ecx], ax
    fnclex
    dec ecx
    jnz both_faults
    fninit
    hlt
