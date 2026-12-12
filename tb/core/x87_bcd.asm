; x87_bcd: M5d2c's FBLD and FBSTP (step4_plan.md M5d2) against the model at every retirement: FBLD of packed
; decimals (18 digits, digits A to F, -0, the sign byte's other bits); FBSTP of values of every class under each RC
; (halves, ties, values below 1, 10^18 - 1 and past it, infinities, NaNs, denormals, unnormals), the status word
; kept in memory beside each; FBSTP with IE unmasked (kept: nothing stored, nothing popped); both at addresses not
; 4-aligned (the assist's long forms); FBLD, FBSTP and a divide back to back (the iterative units' one slot), and
; their results into adds; the stack faults: FBSTP of an empty ST(0), FBLD onto a full stack.
    fninit
    mov esi, OFFSET decimals               ; FBLD: each into ST(0), stored as an m80
    mov edi, 2000h
    mov ecx, 8
each_decimal:
    fbld tbyte ptr [esi]
    fnstsw word ptr [edi]
    fstp tbyte ptr [edi+2]
    add esi, 10
    add edi, 12
    dec ecx
    jnz each_decimal

    mov ebp, 0                             ; FBSTP: RC in bits 11:10
each_control:
    mov eax, ebp
    shl eax, 10
    or eax, 037Fh
    mov dword ptr [1100h], eax
    fldcw word ptr [1100h]
    mov esi, OFFSET values
    mov edi, ebp
    imul edi, edi, 200h
    add edi, 2100h
    mov ecx, 12
each_value:
    fnclex
    fld tbyte ptr [esi]
    fbstp tbyte ptr [edi]
    fnstsw word ptr [edi+10]
    add esi, 12
    add edi, 12
    dec ecx
    jnz each_value
    inc ebp
    cmp ebp, 4
    jnz each_control
    fninit

    ; FBSTP with IE unmasked: kept, ST(0) still there
    mov dword ptr [1104h], 037Eh           ; IM unmasked
    fldcw word ptr [1104h]
    mov esi, OFFSET values
    fld tbyte ptr [esi+84]                 ; -infinity: IE
    fbstp tbyte ptr [2900h]
    fnstsw word ptr [290Ah]
    fnclex
    fstp tbyte ptr [290Ch]
    fninit

    ; not 4-aligned: the long forms
    fbld tbyte ptr [decimals+1]
    fld st(0)
    fbstp tbyte ptr [2A03h]
    fnstsw word ptr [2A0Eh]
    fbld tbyte ptr [2A03h]
    fsubp st(1), st
    fstp tbyte ptr [2A12h]
    fld tbyte ptr [values+36]              ; -0.875: C1 from the long form's first micro-op
    fbstp tbyte ptr [2A1Dh]
    fnstsw word ptr [2A28h]

    ; back to back: a divide, FBSTP, FBLD into adds
    fldpi
    fld1
    mov ecx, 8
    mov edi, 2B00h
chain:
    fdiv st, st(1)
    fbstp tbyte ptr [edi]
    fbld tbyte ptr [edi]
    fadd st, st(1)
    fmul st, st(0)
    fld st(0)
    fbstp tbyte ptr [edi+10]
    add edi, 20
    dec ecx
    jnz chain
    fstp tbyte ptr [edi]
    fninit

    ; the stack faults
    fbstp tbyte ptr [2C00h]                ; ST(0) empty: the indefinite stored
    fnstsw word ptr [2C0Ah]
    fninit
    fld1
    fld1
    fld1
    fld1
    fld1
    fld1
    fld1
    fldpi
    fbld tbyte ptr [decimals]              ; onto a full stack
    fnstsw word ptr [2C0Ch]
    fstp tbyte ptr [2C0Eh]
    hlt

    ALIGN 4
decimals:                                  ; packed decimals: digits 1 and 0 in the first byte, the sign last
    db 21h, 43h, 0, 0, 0, 0, 0, 0, 0, 0                         ; 4321
    db 99h, 99h, 99h, 99h, 99h, 99h, 99h, 99h, 99h, 80h        ; -(10^18 - 1)
    db 0, 0, 0, 0, 0, 0, 0, 0, 0, 80h                           ; -0
    db 0Ah, 0FFh, 0, 0, 0, 0, 0, 0, 0, 0                        ; digits A to F: their values
    db 0FFh, 0FFh, 0FFh, 0FFh, 0FFh, 0FFh, 0FFh, 0FFh, 0FFh, 0  ; all F
    db 1, 0, 0, 0, 0, 0, 0, 0, 0, 7Fh                           ; 1, the sign byte's other bits
    db 0, 0, 0, 0, 0, 0, 0, 0, 12h, 0                           ; digits 17 and 16 alone
    db 89h, 67h, 45h, 23h, 01h, 89h, 67h, 45h, 23h, 81h        ; -234567890123456789
    ALIGN 4
values:                                    ; m80s (the significand's dwords, the sign and exponent)
    dd 0, 0A0000000h, 4000h                ; 2.5 (a tie)
    dd 0, 0A0000000h, 0C000h               ; -2.5
    dd 0, 80000000h, 3FFEh                 ; 0.5
    dd 0, 0E0000000h, 0BFFEh               ; -0.875
    dd 763FFFF0h, 0DE0B6B3Ah, 403Ah        ; 10^18 - 1
    dd 763FFFF8h, 0DE0B6B3Ah, 403Ah        ; 10^18 - 0.5: past the range by RC (IE)
    dd 0, 0, 8000h                         ; -0
    dd 0, 80000000h, 0FFFFh                ; -infinity: IE
    dd 1, 0C0000000h, 7FFFh                ; a QNaN: IE
    dd 5, 0, 0                             ; a denormal
    dd 0, 0, 3FFFh                         ; an unnormal: IE
    dd 89ABCDEFh, 0F0000000h, 401Fh        ; a fraction near 2^32
