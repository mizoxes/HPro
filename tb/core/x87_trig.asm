; x87_trig: M5d3a's FSIN, FCOS and FSINCOS, M5d3b's FPTAN, M5d3c's FPATAN and M5d3d's F2XM1, FYL2X and
; FYL2XP1 (step4_plan.md M5d3) against the model at every retirement, the results within an ulp (D78: the bench
; copies the core's into the model) and the truth rounded by RC: each on values of every class under each RC
; (zeros, denormals, a pseudo-denormal, tiny values, values below pi/4 and up to 2^62, near multiples of pi/2,
; 2^63 and past it: C2, nothing changed; infinities, NaNs, an unnormal; FPATAN and FYL2X of every pair of them;
; F2XM1 of its own, about +-1 and inside, and FYL2XP1 of them by each value), the status word kept in memory
; beside each; ZE, OE and UE unmasked (the logarithms'); IE
; unmasked (kept: the registers as they were); a denormal with UM unmasked (wrapped) and DM (kept); back to back,
; and into adds and multiplies; one-clock operations beside the unit at every clock (its claimed write); the stack
; faults (C3 and C0 kept, FPREM's too; FPATAN's, F2XM1's and FYL2X's C2 too): an empty ST(0) or ST(1), FSINCOS
; and FPTAN onto a full stack.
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
    imul edi, edi, 600h
    add edi, 4000h
    mov ecx, 18
each_value:
    fnclex
    fld tbyte ptr [esi]
    fld st(0)
    fsin
    fnstsw word ptr [edi]
    fstp tbyte ptr [edi+2]
    fld st(0)
    fcos
    fnstsw word ptr [edi+12]
    fstp tbyte ptr [edi+14]
    fsincos
    fnstsw word ptr [edi+24]
    fstp tbyte ptr [edi+26]
    fninit
    fldcw word ptr [1100h]
    fld tbyte ptr [esi]
    fptan                                  ; (out of range: x stored, then an empty ST(0)'s indefinite)
    fnstsw word ptr [edi+36]
    fstp tbyte ptr [edi+38]
    fstp tbyte ptr [edi+48]
    fninit
    fldcw word ptr [1100h]
    add esi, 12
    add edi, 60
    dec ecx
    jnz each_value
    inc ebp
    cmp ebp, 4
    jnz each_control
    fninit

    ; FPATAN of every pair of the values, y over x, under each RC
    mov ebp, 0
atan_control:
    mov eax, ebp
    shl eax, 10
    or eax, 037Fh
    mov dword ptr [1100h], eax
    fldcw word ptr [1100h]
    mov edi, ebp
    shl edi, 12
    add edi, 10000h
    mov esi, OFFSET values                 ; y
    mov ecx, 18
atan_y:
    mov ebx, OFFSET values                 ; x
    mov edx, 18
atan_x:
    fnclex
    fld tbyte ptr [esi]
    fld tbyte ptr [ebx]
    fpatan
    fnstsw word ptr [edi]
    fstp tbyte ptr [edi+2]
    add ebx, 12
    add edi, 12
    dec edx
    jnz atan_x
    add esi, 12
    dec ecx
    jnz atan_y
    inc ebp
    cmp ebp, 4
    jnz atan_control
    fninit

    ; F2XM1 of its values under each RC
    mov ebp, 0
power_control:
    mov eax, ebp
    shl eax, 10
    or eax, 037Fh
    mov dword ptr [1100h], eax
    fldcw word ptr [1100h]
    mov edi, ebp
    shl edi, 9
    add edi, 12000h
    mov esi, OFFSET powers
    mov ecx, 24
power_value:
    fnclex
    fld tbyte ptr [esi]
    f2xm1
    fnstsw word ptr [edi]
    fstp tbyte ptr [edi+2]
    add esi, 12
    add edi, 12
    dec ecx
    jnz power_value
    inc ebp
    cmp ebp, 4
    jnz power_control
    fninit

    ; FYL2X of every pair of the values, FYL2XP1 of each value by each of F2XM1's, y over x, under each RC
    mov ebp, 0
log_control:
    mov eax, ebp
    shl eax, 10
    or eax, 037Fh
    mov dword ptr [1100h], eax
    fldcw word ptr [1100h]
    mov edi, ebp
    imul edi, edi, 3000h
    add edi, 13000h
    mov esi, OFFSET values                 ; y
    mov ecx, 18
log_y:
    mov ebx, OFFSET values                 ; FYL2X's x
    mov edx, 18
log_x:
    fnclex
    fld tbyte ptr [esi]
    fld tbyte ptr [ebx]
    fyl2x
    fnstsw word ptr [edi]
    fstp tbyte ptr [edi+2]
    add ebx, 12
    add edi, 12
    dec edx
    jnz log_x
    mov ebx, OFFSET powers                 ; FYL2XP1's x
    mov edx, 24
log_plus_one_x:
    fnclex
    fld tbyte ptr [esi]
    fld tbyte ptr [ebx]
    fyl2xp1
    fnstsw word ptr [edi]
    fstp tbyte ptr [edi+2]
    add ebx, 12
    add edi, 12
    dec edx
    jnz log_plus_one_x
    add esi, 12
    dec ecx
    jnz log_y
    inc ebp
    cmp ebp, 4
    jnz log_control
    fninit

    ; the logarithms' ZE, OE and UE unmasked (kept; wrapped), and OE masked (infinity)
    mov dword ptr [1110h], 037Bh
    fldcw word ptr [1110h]
    fld1
    fldz
    fyl2x                                  ; 1 log2 0, ZE unmasked: kept
    fnstsw word ptr [2BE0h]
    fnclex
    fstp tbyte ptr [2BE2h]
    fstp tbyte ptr [2BECh]
    fninit
    fld tbyte ptr [logs]                   ; the largest y
    fld tbyte ptr [logs+12]                ; 2^1000
    fyl2x                                  ; OE masked: infinity
    fnstsw word ptr [2BF0h]
    fstp tbyte ptr [2BF2h]
    fnclex
    mov dword ptr [1114h], 0377h
    fldcw word ptr [1114h]
    fld tbyte ptr [logs]
    fld tbyte ptr [logs+12]
    fyl2x                                  ; OE unmasked: wrapped
    fnstsw word ptr [2C00h]
    fnclex
    fstp tbyte ptr [2C02h]
    fninit
    mov dword ptr [1118h], 036Fh
    fldcw word ptr [1118h]
    fld tbyte ptr [logs+24]                ; the smallest normal y
    fld tbyte ptr [logs+36]                ; 1 + 2^-10
    fyl2x                                  ; UE unmasked: wrapped
    fnstsw word ptr [2C10h]
    fnclex
    fstp tbyte ptr [2C12h]
    fld tbyte ptr [logs+24]
    fld tbyte ptr [powers+48]              ; 2^-70: FYL2XP1's
    fyl2xp1
    fnstsw word ptr [2C1Ch]
    fnclex
    fstp tbyte ptr [2C1Eh]
    fninit

    ; IE unmasked: kept, ST(0) as it was
    mov dword ptr [1104h], 037Eh
    fldcw word ptr [1104h]
    fld tbyte ptr [values+168]             ; +infinity
    fsin
    fnstsw word ptr [2A00h]
    fnclex
    fptan                                  ; (nothing pushed)
    fnstsw word ptr [2A0Ch]
    fnclex
    fstp tbyte ptr [2A02h]
    fninit
    fldcw word ptr [1104h]
    fld1
    fld tbyte ptr [values+204]             ; an SNaN
    fpatan                                 ; (kept: both as they were)
    fnstsw word ptr [2B00h]
    fnclex
    fstp tbyte ptr [2B02h]
    fstp tbyte ptr [2B0Ch]
    fninit
    fldcw word ptr [1104h]
    fld tbyte ptr [values+204]             ; an SNaN
    f2xm1                                  ; (kept)
    fnstsw word ptr [2BC0h]
    fnclex
    fstp tbyte ptr [2BC2h]
    fninit

    ; a denormal with UM unmasked (its sine wrapped, FSINCOS's too) and with DM unmasked (kept: nothing written)
    mov dword ptr [1108h], 036Fh
    fldcw word ptr [1108h]
    fld tbyte ptr [values+24]              ; a denormal
    fld st(0)
    fsin
    fnstsw word ptr [2A60h]
    fnclex
    fstp tbyte ptr [2A62h]
    fld st(0)
    fcos
    fnstsw word ptr [2A6Ch]
    fnclex
    fstp tbyte ptr [2A6Eh]
    fld st(0)
    fsincos
    fnstsw word ptr [2A78h]
    fnclex
    fstp tbyte ptr [2A7Ah]
    fstp tbyte ptr [2A84h]
    fptan
    fnstsw word ptr [2A98h]
    fnclex
    fstp tbyte ptr [2A9Ah]
    fstp tbyte ptr [2AA4h]
    fninit
    fldpi                                  ; (pi in the register FSINCOS and FPTAN would push into)
    fldpi
    fninit
    mov dword ptr [110Ch], 037Dh
    fldcw word ptr [110Ch]
    fld tbyte ptr [values+24]
    fsin
    fnstsw word ptr [2A90h]
    fnclex
    fcos
    fnstsw word ptr [2A92h]
    fnclex
    fsincos
    fnstsw word ptr [2A94h]
    fnclex
    fptan
    fnstsw word ptr [2AB0h]
    fnclex
    fstp tbyte ptr [2A96h]
    fninit
    fldcw word ptr [110Ch]
    fld1
    fld tbyte ptr [values+24]
    fpatan                                 ; 1 over a denormal, DM unmasked: kept
    fnstsw word ptr [2B20h]
    fnclex
    fstp tbyte ptr [2B22h]
    fstp tbyte ptr [2B2Ch]
    fninit
    fldcw word ptr [1108h]
    fld tbyte ptr [values+24]
    fld1
    fpatan                                 ; a denormal over 1, UM unmasked: wrapped
    fnstsw word ptr [2B40h]
    fnclex
    fstp tbyte ptr [2B42h]
    fld tbyte ptr [values+24]
    f2xm1                                  ; a denormal, UM unmasked: wrapped
    fnstsw word ptr [2BA0h]
    fnclex
    fstp tbyte ptr [2BA2h]
    fninit
    fldcw word ptr [110Ch]
    fld tbyte ptr [values+24]
    f2xm1                                  ; DM unmasked: kept
    fnstsw word ptr [2BB0h]
    fnclex
    fstp tbyte ptr [2BB2h]
    fninit

    ; back to back, into adds and multiplies
    fldpi
    fld1
    mov ecx, 8
chain:
    fadd st, st(1)
    fsin
    fld st(0)
    fcos
    fmul st, st(1)
    fsincos
    faddp st(1), st
    fstp st(1)
    fmul st, st(0)
    fptan
    faddp st(1), st
    fld1
    fpatan
    fld st(0)
    fld1
    fchs
    fpatan
    faddp st(1), st
    fld st(0)
    fsin
    f2xm1
    faddp st(1), st
    fld st(0)
    fld st(0)
    fabs
    fyl2x
    fld1
    fld st(1)
    fsin
    fyl2xp1
    faddp st(1), st
    faddp st(1), st
    dec ecx
    jnz chain
    fstp tbyte ptr [2A10h]
    fninit

    ; the write the unit claims: one-clock operations on another register (FXCH renames at allocation) ready at
    ; every clock while FSIN and FSINCOS run, one of them in the claimed clock
    fldpi
    fld1
    mov ecx, 4
beside_unit:
    fsin
    fxch st(1)
    mov edx, 12
one_clock:
    fchs
    fchs
    fchs
    dec edx
    jnz one_clock
    fxch st(1)
    fsincos
    fxch st(2)
    mov edx, 12
one_clock_again:
    fabs
    fchs
    fabs
    dec edx
    jnz one_clock_again
    fxch st(2)
    fstp st(0)
    dec ecx
    jnz beside_unit
    fstp tbyte ptr [2A50h]
    fstp tbyte ptr [2A5Ah]
    fninit
    fldpi
    fld1
    mov ecx, 4
beside_tangent:
    fptan                                  ; 1.0, the tangent, pi
    fxch st(2)
    mov edx, 24
one_clock_tangent:
    fchs
    fabs
    dec edx
    jnz one_clock_tangent
    fxch st(2)
    fstp st(0)
    dec ecx
    jnz beside_tangent
    fstp tbyte ptr [2AC0h]
    fstp tbyte ptr [2ACAh]
    fninit
    fldpi
    fld1
    fld1
    mov ecx, 4
beside_arctangent:
    fpatan                                 ; atan(1 / x), pi
    fld1
    fxch st(2)
    mov edx, 24
one_clock_arctangent:
    fchs
    fabs
    dec edx
    jnz one_clock_arctangent
    fxch st(2)
    dec ecx
    jnz beside_arctangent
    fstp tbyte ptr [2B60h]
    fstp tbyte ptr [2B6Ah]
    fstp tbyte ptr [2B74h]
    fninit

    ; the stack faults (C3 and C0 kept: set first by an unordered compare, a QNaN's)
    fld tbyte ptr [values+180]
    fcomp st(0)
    fsin                                   ; ST(0) empty
    fnstsw word ptr [2A20h]
    fninit
    fld tbyte ptr [values+180]
    fcomp st(0)
    fld1
    fprem                                  ; ST(1) empty
    fnstsw word ptr [2A40h]
    fstp tbyte ptr [2A42h]
    fninit
    fsincos                                ; ST(0) empty: both the indefinite
    fnstsw word ptr [2A22h]
    fninit
    fld tbyte ptr [values+180]
    fcomp st(0)
    fptan                                  ; ST(0) empty: both the indefinite, C3 and C0 kept
    fnstsw word ptr [2AE0h]
    fninit
    fld tbyte ptr [values+180]
    fcomp st(0)
    fld1
    fpatan                                 ; ST(1) empty: the indefinite, popped; C3, C2 and C0 kept
    fnstsw word ptr [2B80h]
    fstp tbyte ptr [2B82h]
    fninit
    fld tbyte ptr [values+180]
    fcomp st(0)
    fpatan                                 ; both empty
    fnstsw word ptr [2B8Ch]
    fstp tbyte ptr [2B8Eh]
    fninit
    fld tbyte ptr [values+180]
    fcomp st(0)
    f2xm1                                  ; ST(0) empty: the indefinite; C3, C2 and C0 kept
    fnstsw word ptr [2BD0h]
    fstp tbyte ptr [2BD2h]
    fninit
    fld tbyte ptr [values+180]
    fcomp st(0)
    fld1
    fyl2x                                  ; ST(1) empty: the indefinite, popped; C3, C2 and C0 kept
    fnstsw word ptr [2C20h]
    fstp tbyte ptr [2C22h]
    fninit
    fld tbyte ptr [values+180]
    fcomp st(0)
    fyl2xp1                                ; both empty
    fnstsw word ptr [2C2Ch]
    fstp tbyte ptr [2C2Eh]
    fninit
    fld1
    fld1
    fld1
    fld1
    fld1
    fld1
    fld1
    fldpi
    fptan                                  ; onto a full stack
    fnstsw word ptr [2AE2h]
    fstp tbyte ptr [2AE4h]
    fstp tbyte ptr [2AEEh]
    fninit
    fld1
    fld1
    fld1
    fld1
    fld1
    fld1
    fld1
    fldpi
    fsincos                                ; onto a full stack
    fnstsw word ptr [2A24h]
    fstp tbyte ptr [2A26h]
    fstp tbyte ptr [2A30h]
    hlt

    ALIGN 4
values:                                    ; m80s (the significand's dwords, the sign and exponent)
    dd 0, 0, 0                             ; +0
    dd 0, 0, 8000h                         ; -0
    dd 5, 0, 0                             ; a denormal
    dd 0, 80000000h, 8000h                 ; -(a pseudo-denormal)
    dd 0, 80000000h, 3FD7h                 ; 2^-40
    dd 12345678h, 9ABCDEF0h, 3FFEh         ; 0.6...
    dd 2168C234h, 0C90FDAA2h, 3FFEh        ; pi/4 (its 64 bits)
    dd 0, 80000000h, 3FFFh                 ; 1
    dd 2168C234h, 0C90FDAA2h, 3FFFh        ; pi/2 (its 64 bits)
    dd 2168C235h, 0C90FDAA2h, 0C000h       ; -pi
    dd 89ABCDEFh, 0F0000000h, 401Fh        ; near 2^32
    dd 0FFFFFFFFh, 0FFFFFFFFh, 403Dh       ; just below 2^63
    dd 0, 80000000h, 403Eh                 ; 2^63: C2
    dd 0, 0C0000000h, 0C044h               ; past it: C2
    dd 0, 80000000h, 7FFFh                 ; +infinity: IE
    dd 1, 0C0000000h, 7FFFh                ; a QNaN
    dd 0, 0, 3FFFh                         ; an unnormal: IE
    dd 1, 80000000h, 7FFFh                 ; an SNaN: IE, quieted
powers:                                    ; F2XM1's m80s
    dd 0, 0, 0                             ; +0
    dd 0, 0, 8000h                         ; -0
    dd 5, 0, 0                             ; a denormal
    dd 0, 80000000h, 8000h                 ; -(a pseudo-denormal)
    dd 0, 80000000h, 3FB9h                 ; 2^-70
    dd 0FEDCBA98h, 87654321h, 0BFD7h       ; -2^-40...
    dd 0, 80000000h, 3FF6h                 ; 2^-9: k 1
    dd 0FFFFFFFFh, 0FFFFFFFFh, 3FF4h       ; just below 2^-10: k 0
    dd 12345678h, 9ABCDEF0h, 3FFEh         ; 0.6...
    dd 12345678h, 9ABCDEF0h, 0BFFEh        ; -0.6...
    dd 0, 80000000h, 3FFEh                 ; 0.5
    dd 0, 80000000h, 0BFFEh                ; -0.5
    dd 0FFFFFFFFh, 0FFFFFFFFh, 3FFEh       ; just below 1
    dd 0FFFFFFFFh, 0FFFFFFFFh, 0BFFEh      ; just above -1
    dd 0, 80000000h, 3FFFh                 ; 1: 1, PE
    dd 0, 80000000h, 0BFFFh                ; -1: -0.5, PE
    dd 1, 80000000h, 3FFFh                 ; past 1: x, PE
    dd 0, 0C0000000h, 0C044h               ; far past -1: x, PE
    dd 0, 80000000h, 7FFFh                 ; +infinity: itself
    dd 0, 80000000h, 0FFFFh                ; -infinity: -1
    dd 1, 0C0000000h, 7FFFh                ; a QNaN
    dd 1, 80000000h, 7FFFh                 ; an SNaN: IE, quieted
    dd 0, 0, 3FFFh                         ; an unnormal: IE
    dd 0, 80000000h, 0BFF5h                ; -2^-10: k 0 (its half up)
logs:                                      ; the logarithms' m80s
    dd 0FFFFFFFFh, 0FFFFFFFFh, 7FFEh       ; the largest normal
    dd 0, 80000000h, 43E7h                 ; 2^1000
    dd 0, 80000000h, 0001h                 ; the smallest normal
    dd 0, 80200000h, 3FFFh                 ; 1 + 2^-10
