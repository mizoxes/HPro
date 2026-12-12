; x87_compare: M5b3a's compares and FXAM (step4_plan.md M5) against the model at every retirement (the
; condition codes, IE and DE): each of fourteen values of every class (zeros of either sign, denormals and a
; pseudo-denormal, normals, infinities, QNaNs, an SNaN, the unsupported encodings) against each, by FCOM ST(1),
; DC's alias, FUCOM ST(1), FCOM m32 and m64 (FCOMP's, FUCOMP's and the double pops between); FTST and FXAM of
; each, and FXAM of an empty ST(0); FNSTSW AX after a compare; FCOMPP and FUCOMPP each first after FNCLEX.
    fninit
    mov esi, OFFSET values
    mov ecx, 14
each_a:
    mov edi, OFFSET values
    mov edx, 14
each_b:
    fnclex
    fld tbyte ptr [edi]                    ; ST(1) = b
    fld tbyte ptr [esi]                    ; ST(0) = a
    fucom st(1)                            ; DD E1 (first after FNCLEX: a QNaN raises no IE, before FCOM does)
    fcom st(1)                             ; D8 D1
    fnstsw ax
    db 0DCh, 0D1h                          ; DC D1: FCOM's alias
    fst dword ptr [1100h]                  ; a as m32 (rounded: a near value), b as m64
    fxch st(1)
    fst qword ptr [1108h]
    fxch st(1)
    fcom dword ptr [1100h]
    fcom qword ptr [1108h]
    fld st(0)
    fcomp st(2)                            ; D8 DA
    fld st(1)
    fucomp st(1)                           ; DD E9
    fld st(1)
    fld st(1)
    fcompp                                 ; DE D9
    fld st(1)
    fld st(1)
    fucompp                                ; DA E9
    fld st(0)
    fcomp qword ptr [1108h]
    fstp st(0)
    fstp st(0)
    add edi, 12
    dec edx
    jnz each_b
    fnclex
    fld tbyte ptr [esi]
    ftst
    fxam
    fstp st(0)
    add esi, 12
    dec ecx
    jnz each_a

    ; FXAM of an empty ST(0) (C1 the register's sign, as the x87 keeps it), after a value of each sign
    fninit
    fld1
    fstp st(0)
    fxam
    fnstsw ax
    fld1
    fchs
    fstp st(0)
    fxam
    fnstsw ax

    ; FCOMPP and FUCOMPP of each value against the next, each first after FNCLEX (FCOMPP's IE on a QNaN), the
    ; status word kept in memory (the testbench compares once a clock: the next FNCLEX may retire with it)
    fninit
    mov esi, OFFSET values
    mov edi, 1600h
    mov ecx, 13
each_double_pop:
    fnclex
    fld tbyte ptr [esi+12]
    fld tbyte ptr [esi]
    fcompp
    fnstsw word ptr [edi]
    fnclex
    fld tbyte ptr [esi+12]
    fld tbyte ptr [esi]
    fucompp
    fnstsw word ptr [edi+2]
    add edi, 4
    add esi, 12
    dec ecx
    jnz each_double_pop
    hlt

    ALIGN 4
values:                                    ; m80s: the significand's dwords, then the sign and exponent
    dd 0, 0, 0                             ; +0
    dd 0, 0, 8000h                         ; -0
    dd 1, 0, 0                             ; a denormal
    dd 0, 80000000h, 0                     ; a pseudo-denormal (as the smallest normal)
    dd 0, 80000000h, 1                     ; the smallest normal
    dd 0, 0C0000000h, 3FFFh                ; 1.5
    dd 1, 0C0000000h, 3FFFh                ; 1.5 and a bit
    dd 0, 0C0000000h, 0BFFFh               ; -1.5
    dd 0, 80000000h, 7FFFh                 ; infinity
    dd 0, 80000000h, 0FFFFh                ; -infinity
    dd 0, 0C0000000h, 0FFFFh               ; the indefinite (a QNaN)
    dd 1, 80000000h, 7FFFh                 ; an SNaN
    dd 0, 0, 3FFFh                         ; an unnormal
    dd 0, 0, 7FFFh                         ; a pseudo-infinity
