; x87_exponent: M5d2b's FRNDINT, FSCALE and FXTRACT (step4_plan.md M5d2) against the model at every retirement:
; each on values of every class under each RC (FRNDINT's halves, ties and values below 1; FSCALE by integers and
; fractions, by infinities and zero, into the denormals and past the range; FXTRACT of normals, denormals,
; pseudo-denormals, zeros, infinities, NaNs, unnormals), the status word kept in memory beside each; FSCALE with
; OE and UE unmasked (the wrapped results, and the response beyond them; FNCLEX before any waiting instruction);
; the results into adds and multiplies, back to back; the stack faults: FRNDINT and FXTRACT of an empty ST(0),
; FSCALE with ST(1) empty, FXTRACT onto a full stack.
    fninit
    mov ebp, 0                             ; RC in bits 11:10
each_control:
    mov eax, ebp
    shl eax, 10
    or eax, 037Fh
    mov dword ptr [1100h], eax
    fldcw word ptr [1100h]
    mov esi, OFFSET values
    mov edi, ebp
    imul edi, edi, 400h
    add edi, 2000h
    mov ecx, 14
each_value:
    fnclex
    fld tbyte ptr [esi+12]                 ; ST(1) = b (FSCALE's)
    fld tbyte ptr [esi]                    ; ST(0) = a
    fld st(0)
    frndint
    fnstsw word ptr [edi]
    fstp tbyte ptr [edi+2]
    fnclex
    fld st(0)
    fscale
    fnstsw word ptr [edi+12]
    fstp tbyte ptr [edi+14]
    fnclex
    fld st(0)
    fxtract
    fnstsw word ptr [edi+24]
    fstp tbyte ptr [edi+26]
    fstp tbyte ptr [edi+36]
    fstp st(0)
    fstp st(0)
    add esi, 24
    add edi, 46
    dec ecx
    jnz each_value
    inc ebp
    cmp ebp, 4
    jnz each_control
    fninit

    ; FSCALE with OE, then UE unmasked: wrapped, and beyond the wrapped range
    mov dword ptr [1104h], 0377h           ; OM unmasked
    mov dword ptr [1108h], 036Fh           ; UM unmasked
    mov dword ptr [1110h], 30000           ; n
    mov dword ptr [1114h], 60000
    fldcw word ptr [1104h]
    fild dword ptr [1110h]
    fld1
    fscale                                 ; 2^30000: wrapped down
    fnstsw word ptr [edi]
    fnclex
    fstp tbyte ptr [edi+2]
    fild dword ptr [1114h]
    fld1
    fscale                                 ; 2^60000: beyond, infinity
    fnstsw word ptr [edi+12]
    fnclex
    fstp tbyte ptr [edi+14]
    fstp st(0)
    fstp st(0)
    fldcw word ptr [1108h]
    fild dword ptr [1110h]
    fchs
    fld1
    fscale                                 ; 2^-30000: wrapped up
    fnstsw word ptr [edi+24]
    fnclex
    fstp tbyte ptr [edi+26]
    fild dword ptr [1114h]
    fchs
    fldpi
    fscale                                 ; beyond: zero
    fnstsw word ptr [edi+36]
    fnclex
    fstp tbyte ptr [edi+38]
    fninit

    ; back to back, into adds and multiplies
    fldpi
    fld1
    mov ecx, 10
chain:
    fadd st, st(1)
    frndint
    fxtract
    fmul st, st(2)
    fscale
    fstp st(1)
    fsqrt
    dec ecx
    jnz chain
    fstp tbyte ptr [edi+48]
    fninit

    ; the stack faults
    frndint                                ; ST(0) empty
    fnstsw word ptr [edi+58]
    fxtract                                ; ST(0) empty: both the indefinite
    fnstsw word ptr [edi+60]
    fninit
    fld1
    fscale                                 ; ST(1) empty
    fnstsw word ptr [edi+62]
    fninit
    fld1
    fld1
    fld1
    fld1
    fld1
    fld1
    fld1
    fldpi
    fxtract                                ; onto a full stack
    fnstsw word ptr [edi+64]
    fstp tbyte ptr [edi+66]
    fstp tbyte ptr [edi+76]
    hlt

    ALIGN 4
values:                                    ; a, b: m80s (the significand's dwords, the sign and exponent)
    dd 0, 0C0000000h, 3FFFh,      0, 80000000h, 4002h       ; 1.5 (a tie); n 8
    dd 0, 0A0000000h, 4000h,      0, 0C0000000h, 0C001h     ; 2.5 (a tie); n -6
    dd 0, 0E0000000h, 0BFFEh,     0, 0B0000000h, 4001h      ; -0.875; n 5.5 (5)
    dd 0, 80000000h, 3FFDh,       0, 0FFFF0000h, 400Eh      ; 0.25; n 65535
    dd 0FFFFFFFFh, 0FFFFFFFFh, 403Dh,  0, 0C0000000h, 0C00Ch   ; 2^62 + .. (no fraction past 2^63); n -12288
    dd 89ABCDEFh, 0F0000000h, 401Fh,  0, 80000000h, 7FFFh   ; a fraction; n +infinity
    dd 5, 0, 0,                   0, 80000000h, 0FFFFh      ; a denormal; n -infinity
    dd 0, 0C0000000h, 0,          0, 0, 8000h               ; a pseudo-denormal; n -0
    dd 0, 0, 8000h,               0, 80000000h, 7FFFh       ; -0; +infinity: IE
    dd 0, 80000000h, 0FFFFh,      0, 80000000h, 4001h       ; -infinity
    dd 1, 0C0000000h, 7FFFh,      0, 80000000h, 3FFFh       ; a QNaN
    dd 0, 80000000h, 3FFFh,       1, 80000000h, 7FFFh       ; 1; an SNaN: IE
    dd 0, 0, 3FFFh,               0, 80000000h, 3FFFh       ; an unnormal: IE
    dd 0, 80000000h, 0001h,       0, 0C0000000h, 0C000h     ; the smallest normal; n -3: a denormal
