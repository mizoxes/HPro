; x87_integers: M5b3b's integer forms (step4_plan.md M5) against the model at every retirement: FIST and
; FISTP to m16, m32 and m64 of sixteen values (ties, the formats' edges and beyond, -2^(n-1) itself, the
; specials) under each RC; FILD m16, m32 and m64 of each format's edges, each loaded value then FIADD, FISUB,
; FISUBR, FICOM and FICOMP by each m16 and m32 integer; FILD straight after the FISTP of its integer (forwarded);
; FILD m64 and FISTP m64 not 4-aligned (the assist).
    fninit
    mov ebx, 0                             ; the RC in the control word
each_rounding:
    mov eax, ebx
    shl eax, 10
    or eax, 037Fh
    mov dword ptr [1100h], eax
    fldcw word ptr [1100h]
    mov esi, OFFSET values
    mov ecx, 16
each_value:
    fnclex
    fld tbyte ptr [esi]
    fist word ptr [1200h]
    fist dword ptr [1204h]
    fld st(0)
    fistp word ptr [1208h]
    fld st(0)
    fistp dword ptr [120Ch]
    fld st(0)
    fistp qword ptr [1210h]
    fild word ptr [1208h]                  ; (each store forwarded to its load)
    fild dword ptr [120Ch]
    fild qword ptr [1210h]
    fistp qword ptr [1219h]                ; not 4-aligned: the assist's four dwords
    fild qword ptr [1219h]
    fstp st(0)
    fstp st(0)
    fstp st(0)
    fstp st(0)
    add esi, 12
    dec ecx
    jnz each_value
    inc ebx
    cmp ebx, 4
    jne each_rounding

    ; each integer loaded, then each other as an operand
    fninit
    mov esi, OFFSET integers
    mov ecx, 8
each_integer:
    fild word ptr [esi]
    fild dword ptr [esi]
    fild qword ptr [esi]
    mov edi, OFFSET integers
    mov edx, 8
each_operand:
    fnclex
    fiadd word ptr [edi]
    fisub dword ptr [edi]
    fisubr word ptr [edi]
    fld st(1)
    fiadd dword ptr [edi]
    fisubr dword ptr [edi]
    fisub word ptr [edi]
    ficom word ptr [edi]
    ficom dword ptr [edi]
    ficomp word ptr [edi]                  ; (pops the copy)
    fld st(0)
    ficomp dword ptr [edi]
    add edi, 8
    dec edx
    jnz each_operand
    fstp st(0)
    fstp st(0)
    fstp st(0)
    add esi, 8
    dec ecx
    jnz each_integer

    ; FILD m64 not 4-aligned (its two dwords merged), FIADD's operand after
    mov dword ptr [1301h], 89ABCDEFh
    mov dword ptr [1305h], 81234567h
    fild qword ptr [1301h]
    fiadd dword ptr [1301h]
    fistp qword ptr [1302h]
    hlt

    ALIGN 4
values:                                    ; m80s: the significand's dwords, then the sign and exponent
    dd 0, 0A0000000h, 4000h                ; 2.5 (a tie)
    dd 0, 0A0000000h, 0C000h               ; -2.5
    dd 0, 80000000h, 3FFEh                 ; 0.5
    dd 0, 0C0000000h, 0BFFEh               ; -0.75
    dd 0, 80000000h, 400Eh                 ; 32768 (beyond m16)
    dd 0, 80000000h, 0C00Eh                ; -32768 (m16's most negative)
    dd 0, 80008000h, 0C00Eh                ; -32768.5
    dd 0, 0FFFFFFFFh, 401Dh                ; 2^31 - 0.5
    dd 0, 80000000h, 0C01Eh                ; -2^31
    dd 0FFFFFFFFh, 0FFFFFFFFh, 403Dh       ; 2^63 - 0.5 (beyond m64 once rounded up)
    dd 0, 80000000h, 0C03Eh                ; -2^63
    dd 0, 80000000h, 403Eh                 ; 2^63
    dd 0, 0, 8000h                         ; -0
    dd 1, 0, 0                             ; a denormal
    dd 0, 80000000h, 7FFFh                 ; infinity
    dd 0, 0C0000000h, 0FFFFh               ; the indefinite (a QNaN)
integers:                                  ; qwords (low dword first): their low word and dword the m16 and m32
    dd 0, 0
    dd 1, 0
    dd 0FFFFFFFFh, 0FFFFFFFFh              ; -1
    dd 7FFFh, 0
    dd 80000000h, 0FFFFFFFFh               ; (m16 0, m32 -2^31)
    dd 0FFFFFFFFh, 7FFFFFFFh               ; 2^63 - 1
    dd 0, 80000000h                        ; -2^63
    dd 89ABCDEFh, 01234567h
