; x87_remainder: M5d2a's FPREM and FPREM1 (step4_plan.md M5d2) against the model at every retirement: each on
; value pairs of every class (exact and inexact quotients, a quotient's tie for FPREM1, exponents' differences
; of -2, -1, 0, 1, 63, 64 and beyond, remainders into the denormals and of zero, zeros, infinities, NaNs,
; denormals, pseudo-denormals, unnormals), the status word kept in memory beside each; the partial reductions
; looped to the end as a program does (FNSTSW AX, SAHF, JP: C2 into PF), over thousands of bits; FPREM behind a
; divide (the divider busy) and its result into an add; FPREM with ST(1) empty (a stack fault); FPREM on a
; mispredicted path, flushed while the divider runs.
    fninit
    mov esi, OFFSET pairs
    mov edi, 2000h
    mov ecx, 20
each_pair:
    fnclex
    fld tbyte ptr [esi+12]                 ; ST(1) = b
    fld tbyte ptr [esi]                    ; ST(0) = a
    fprem
    fnstsw word ptr [edi]
    fstp tbyte ptr [edi+4]
    fnclex
    fld tbyte ptr [esi]
    fprem1
    fnstsw word ptr [edi+2]
    fstp tbyte ptr [edi+14]
    fstp st(0)
    add esi, 24
    add edi, 24
    dec ecx
    jnz each_pair

    ; the partial reductions to the end: a program's loop on C2
    mov esi, OFFSET looped
    mov ecx, 4
each_loop:
    fnclex
    fld tbyte ptr [esi+12]
    fld tbyte ptr [esi]
again:
    fprem
    fnstsw ax
    sahf
    jp again
    fstp tbyte ptr [edi]
    fld tbyte ptr [esi]
again_nearest:
    fprem1
    fnstsw ax
    sahf
    jp again_nearest
    fstp tbyte ptr [edi+10]
    fstp st(0)
    add esi, 24
    add edi, 20
    dec ecx
    jnz each_loop

    ; behind a divide, into an add; then ST(1) empty
    fninit
    fldpi
    fldl2e
    fdiv st, st(1)
    fld st(0)
    fprem
    fadd st, st(1)
    fprem1
    fst qword ptr [edi]
    fninit
    fldpi
    fprem                                  ; ST(1) empty: the indefinite, IE, SF
    fnstsw word ptr [edi+10]
    fstp tbyte ptr [edi+12]
    fnclex

    ; FPREM on a mispredicted path, flushed while the divider runs; then one that runs
    fldpi
    fld1
    mov ecx, 8
flushed:
    test ecx, 1
    jz skip
    fprem
skip:
    fsqrt
    dec ecx
    jnz flushed
    fstp tbyte ptr [edi+24]
    hlt

    ALIGN 4
pairs:                                     ; a, b: m80s (the significand's dwords, the sign and exponent)
    dd 0, 0E0000000h, 4001h,      0, 0C0000000h, 4000h      ; 7 rem 3: q 2
    dd 0, 0E0000000h, 0C001h,     0, 0C0000000h, 4000h      ; -7 rem 3
    dd 0, 0F0000000h, 4001h,      0, 80000000h, 4000h       ; 7.5 rem 2: FPREM1's q 4, -0.5
    dd 0, 0A0000000h, 4001h,      0, 80000000h, 4000h       ; 5 rem 2: a tie, FPREM1's q even
    dd 0, 0E0000000h, 4001h,      0, 0E0000000h, 4001h      ; 7 rem 7: zero
    dd 0, 0C0000000h, 3FFEh,      0, 80000000h, 3FFFh       ; 0.75 rem 1: D -1, FPREM1 -0.25
    dd 0, 80000000h, 3FFDh,       0, 80000000h, 3FFFh       ; 0.25 rem 1: D -2
    dd 89ABCDEFh, 0F0000000h, 403Eh,  12345678h, 9ABCDEF0h, 3FFFh   ; D 63: 64 quotient bits
    dd 89ABCDEFh, 0F0000000h, 403Fh,  12345678h, 9ABCDEF0h, 3FFFh   ; D 64: a partial reduction
    dd 0, 80000000h, 4063h,       0, 0C0000000h, 4000h      ; 2^100 rem 3: partial
    dd 0, 0, 0,                   0, 0C0000000h, 4000h      ; 0 rem 3
    dd 0, 0C0000000h, 4000h,      0, 0, 8000h               ; 3 rem -0: IE
    dd 0, 80000000h, 7FFFh,       0, 0C0000000h, 4000h      ; inf rem 3: IE
    dd 0, 0C0000000h, 4000h,      0, 80000000h, 0FFFFh      ; 3 rem -inf: 3
    dd 1, 0C0000000h, 7FFFh,      0, 80000000h, 3FFFh       ; a QNaN
    dd 0, 80000000h, 3FFFh,       1, 80000000h, 7FFFh       ; an SNaN: IE
    dd 0, 80000000h, 2,           0, 0C0000000h, 1          ; 2^-16381 rem 1.5 × 2^-16382: a denormal remainder
    dd 0, 0C0000000h, 0,          0, 0C0000000h, 4000h      ; a pseudo-denormal rem 3
    dd 0, 0, 3FFFh,               0, 80000000h, 3FFFh       ; an unnormal: IE
    dd 0FFFFFFFFh, 0FFFFFFFFh, 0BFFFh,  1, 80000000h, 3FFEh ; -1.99.. rem 0.5..: q 3
looped:
    dd 0, 80000000h, 43E7h,       0C2168C23h, 0C90FDAA2h, 4000h   ; 2^1000 rem pi
    dd 0FFFFFFFFh, 0FFFFFFFFh, 7FFEh,  0, 0C0000000h, 4000h  ; the largest rem 3: 260 reductions
    dd 0, 80000000h, 7FFEh,       3, 0, 0                   ; 2^16383 rem 3 × the smallest denormal: 520
    dd 0, 0C0000000h, 0C3FFh,     12345678h, 9ABCDEF0h, 0BFF0h   ; -3 × 2^1024 rem a negative
