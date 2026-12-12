; x87_divide: M5c2's FDIV, FDIVR, their popping forms, FIDIV, FIDIVR and FSQRT (step4_plan.md M5) against the
; model at every retirement: every register form (D8 ST, ST(i); DC ST(i), ST; DE's popping ones), m32, m64,
; and FIDIV, FIDIVR m16 and m32, under every PC and RC (each exception masked), on value pairs of every class
; (zero over zero, infinity over infinity, a finite number over zero, denormals, quotients into the denormals,
; overflow, divisors of significand 1.0, exact quotients and roots, NaNs, unnormals, negative radicands, the
; status word kept in memory beside each); divides one at a time behind each other (the divider busy), beside
; adds and multiplies whose writes its claim keeps off, FST of a quotient; FDIV straight after FLDCW; an m64
; operand not 4-aligned (the assist); a divide flushed by a mispredicted branch.
    fninit
    mov ebp, 0                             ; the control word: PC in bits 9:8, RC in 11:10
each_control:
    mov eax, ebp
    shl eax, 8
    or eax, 007Fh
    mov dword ptr [1100h], eax
    fldcw word ptr [1100h]
    mov esi, OFFSET pairs
    mov edi, 2000h
    mov ecx, 16
each_pair:
    fnclex
    fld tbyte ptr [esi]                    ; ST(1) = a
    fld tbyte ptr [esi+12]                 ; ST(0) = b
    fld st(1)
    fdiv st, st(1)                         ; D8 F1: a / b
    fnstsw word ptr [edi]
    fstp tbyte ptr [1200h]
    fnclex
    fld st(1)
    fdivr st, st(1)                        ; D8 F9: b / a
    fnstsw word ptr [edi+2]
    fstp tbyte ptr [1210h]
    fnclex
    fld st(1)
    fsqrt                                  ; D9 FA: a's root
    fnstsw word ptr [edi+4]
    fstp tbyte ptr [1220h]
    fnclex
    fld st(1)
    fld st(1)
    fdiv st(1), st                         ; DC F9: a / b
    fdivr st(1), st                        ; DC F1: b / (a / b)
    fdivp st(1), st                        ; DE F9
    fnstsw word ptr [edi+6]
    fstp tbyte ptr [1230h]
    fld st(1)
    fld st(1)
    fdivrp st(1), st                       ; DE F1
    fstp tbyte ptr [1270h]
    fnclex
    fst dword ptr [1240h]                  ; m32, m64 and integer operands
    fst qword ptr [1248h]
    fist word ptr [1250h]
    fist dword ptr [1254h]
    fld st(1)
    fdiv dword ptr [1240h]
    fdivr qword ptr [1248h]
    fidiv word ptr [1250h]
    fidivr dword ptr [1254h]
    fidiv dword ptr [1254h]
    fidivr word ptr [1250h]
    fnstsw word ptr [edi+8]
    fstp tbyte ptr [1260h]
    fstp st(0)
    fstp st(0)
    add esi, 24
    add edi, 10
    dec ecx
    jnz each_pair
    inc ebp
    cmp ebp, 16
    jnz each_control
    fninit

    ; divides behind each other and beside adds and multiplies: dependent, independent, and their writes
    ; around the divider's (its claim seven clocks ahead), FST of each quotient
    mov dword ptr [1310h], 40400000h       ; 3.0 (m32)
    fld dword ptr [1310h]
    fldpi
    fldl2e
    mov ecx, 12
chain:                                     ; ST(0) the chain's value, ST(1) pi, ST(2) 3
    fdiv st, st(1)
    fadd st, st(2)
    fsqrt
    fmul st, st(2)
    fst dword ptr [1300h]
    fld st(1)
    fdiv st, st(3)                         ; independent of the chain: behind its divide
    fld st(2)
    fmul st, st(4)
    fadd st, st(4)
    fxch st(2)
    fsqrt
    faddp st(1), st
    fdivrp st(1), st
    fst qword ptr [1308h]
    fld st(1)
    fdiv st, st(0)                         ; 1.0: no digits, behind the long ones
    fmul st, st(3)
    fstp st(0)
    fld1
    fdivr st, st(3)                        ; a divisor of 1.0: the short path
    fadd st, st(2)
    faddp st(1), st
    mov eax, dword ptr [1300h]
    dec ecx
    jnz chain
    fninit

    ; FDIV straight after an FLDCW, before it retires (its PC and RC the new control word's: renamed)
    mov dword ptr [1D00h], 007Fh           ; PC 24 bits, to nearest
    mov dword ptr [1E00h], 0F7Fh           ; 64 bits, toward zero
    fldpi
    fldl2e
    fldcw word ptr [1D00h]
    fdiv st, st(1)
    fldcw word ptr [1E00h]
    fdiv st, st(1)
    fsqrt
    fstp tbyte ptr [1430h]
    fninit

    ; an m64 operand not 4-aligned
    fldpi
    fst qword ptr [1409h]
    fdivr qword ptr [1409h]
    fstp tbyte ptr [1440h]

    ; a divide on a mispredicted path, flushed while the divider runs; then one that runs
    fldpi
    fldl2e
    mov ecx, 8
flushed:
    test ecx, 1
    jz skip
    fdiv st, st(1)
skip:
    fsqrt
    dec ecx
    jnz flushed
    fstp tbyte ptr [1450h]
    hlt

    ALIGN 4
pairs:                                     ; a, b: m80s (the significand's dwords, the sign and exponent)
    dd 0, 0F0000000h, 4002h,      0, 0A0000000h, 4000h       ; 30 / 5: exact; 30's root
    dd 0, 0, 8000h,               0, 0A0000000h, 4000h       ; -0 / 5; -0's root
    dd 0, 0, 0,                   0, 0, 8000h               ; 0 / -0: IE
    dd 0, 80000000h, 7FFFh,       0, 80000000h, 0FFFFh      ; inf / -inf: IE
    dd 1, 0C0000000h, 7FFFh,      0, 80000000h, 3FFFh       ; a QNaN
    dd 1, 80000000h, 7FFFh,       2, 0C0000000h, 0FFFFh     ; an SNaN and a QNaN: IE
    dd 0FFFFFFFFh, 0FFFFFFFFh, 7000h,  0FFFFFFFFh, 0FFFFFFFFh, 0FFEh   ; overflow by RC
    dd 0, 80000000h, 1,           0, 0C0000000h, 3FFFh      ; the smallest normal / 1.5: a denormal
    dd 1, 0, 0,                   0, 0, 8000h               ; a denormal / -0: ZE alone
    dd 3, 0, 0,                   0, 80000000h, 3FC0h       ; a denormal / 2^-63: the short path
    dd 0, 0C0000000h, 0,          0, 80000000h, 3FFFh       ; a pseudo-denormal / 1
    dd 0, 80000000h, 0C001h,      0, 0C0000000h, 0BFFFh     ; -4 / -1.5; -4's root: IE
    dd 0, 0C0000000h, 4000h,      0, 0E0000000h, 4000h      ; 3 / 3.5: a tie or not by PC
    dd 0, 0, 3FFFh,               0, 80000000h, 3FFFh       ; an unnormal: IE
    dd 0AAAAAAAAh, 0AAAAAAAAh, 43FFh,  55555555h, 0D5555555h, 0C3FEh   ; long runs
    dd 89ABCDEFh, 0F0000000h, 3FFFh,  12345678h, 9ABCDEF0h, 3FFFh      ; inexact at every precision
