; x87_multiply: M5b4b's FMUL, FMULP and FIMUL (step4_plan.md M5) against the model at every retirement: every
; register form (D8 ST, ST(i); DC ST(i), ST; DE's popping one), m32, m64, and FIMUL m16 and m32, under every PC
; and RC (each exception masked), on value pairs of every class (zero times infinity, the signs of zeros,
; denormals, products into the denormals and below them, overflow, ties at each precision, NaNs, unnormals);
; multiplies, adds and one-clock micro-ops dependent and side by side in every order (the write stage each
; latency takes, the wakeup three clocks before it); FST of a product (from the multiplier's last stage); FMUL
; straight after FLDCW; an m64 operand not 4-aligned (the assist).
    fninit
    mov ebp, 0                             ; the control word: PC in bits 9:8, RC in 11:10
each_control:
    mov eax, ebp
    shl eax, 8
    or eax, 007Fh
    mov dword ptr [1100h], eax
    fldcw word ptr [1100h]
    mov esi, OFFSET pairs
    mov ecx, 16
each_pair:
    fnclex
    fld tbyte ptr [esi]                    ; ST(1) = a
    fld tbyte ptr [esi+12]                 ; ST(0) = b
    fld st(1)
    fmul st, st(1)                         ; D8 C9: a × b
    fnstsw ax
    fstp tbyte ptr [1200h]
    fld st(1)
    fld st(1)
    fmul st(1), st                         ; DC C9
    fmulp st(1), st                        ; DE C9: (a × b) × b
    fstp tbyte ptr [1210h]
    fst dword ptr [1240h]                  ; m32, m64 and integer operands
    fst qword ptr [1248h]
    fist word ptr [1250h]
    fist dword ptr [1254h]
    fld st(1)
    fmul dword ptr [1240h]
    fmul qword ptr [1248h]
    fimul word ptr [1250h]
    fimul dword ptr [1254h]
    fstp tbyte ptr [1260h]
    fstp st(0)
    fstp st(0)
    add esi, 24
    dec ecx
    jnz each_pair
    inc ebp
    cmp ebp, 16
    jnz each_control
    fninit

    ; multiplies, adds and one-clock micro-ops: dependent chains, and independent ones granted side by side
    ; (their writes two and four clocks apart), FST of each product
    mov dword ptr [1310h], 3F000000h       ; 0.5 (m32)
    fld dword ptr [1310h]
    fldpi
    fldl2e
    mov ecx, 20
chain:                                     ; ST(0) the chain's value, ST(1) pi, ST(2) 0.5
    fmul st, st(1)
    fadd st, st(2)
    fchs
    fmul st, st(2)
    fmul st, st(2)
    fst dword ptr [1300h]
    fld st(1)
    fmul st, st(3)                         ; independent of the chain: three in flight
    fld st(2)
    fadd st, st(4)
    fxch st(2)
    fmulp st(1), st
    fabs
    faddp st(1), st
    fst qword ptr [1308h]
    fld st(1)
    fmul st, st(0)
    fstp st(0)
    mov eax, dword ptr [1300h]
    dec ecx
    jnz chain
    fninit

    ; FMUL straight after an FLDCW, before it retires (its PC and RC the new control word's: renamed)
    mov dword ptr [1D00h], 007Fh           ; PC 24 bits, to nearest
    mov dword ptr [1E00h], 0F7Fh           ; 64 bits, toward zero
    fldpi
    fldl2e
    fldcw word ptr [1D00h]
    fmul st, st(1)
    fldcw word ptr [1E00h]
    fmul st, st(1)
    fstp tbyte ptr [1430h]
    fninit

    ; an m64 operand not 4-aligned
    fldpi
    fst qword ptr [1409h]
    fmul qword ptr [1409h]
    fstp tbyte ptr [1440h]
    hlt

    ALIGN 4
pairs:                                     ; a, b: m80s (the significand's dwords, the sign and exponent)
    dd 0, 0C0000000h, 3FFFh,      0, 0A0000000h, 4000h       ; 1.5 × 5
    dd 0, 0, 8000h,               0, 0A0000000h, 4000h       ; -0 × 5
    dd 0, 0, 0,                   0, 80000000h, 0FFFFh      ; 0 × -inf: IE
    dd 0, 80000000h, 7FFFh,       0, 0C0000000h, 0C000h     ; inf × -3
    dd 1, 0C0000000h, 7FFFh,      0, 80000000h, 3FFFh       ; a QNaN
    dd 1, 80000000h, 7FFFh,       2, 0C0000000h, 0FFFFh     ; an SNaN and a QNaN: IE
    dd 0FFFFFFFFh, 0FFFFFFFFh, 7000h,  0FFFFFFFFh, 0FFFFFFFFh, 4FFEh   ; overflow by RC
    dd 0, 80000000h, 1,           0, 0C0000000h, 3FFEh      ; the smallest normal × 0.75: a denormal
    dd 1, 0, 0,                   5, 0, 0                   ; denormal × denormal: zero (UE, PE)
    dd 3, 0, 0,                   0, 80000000h, 403Eh       ; a denormal × 2^63
    dd 0, 0C0000000h, 0,          0, 80000000h, 3FFFh       ; a pseudo-denormal × 1
    dd 0FFFFFFFFh, 0FFFFFFFFh, 0001h,  0, 80000001h, 3FFEh  ; the tininess edge: rounding decides
    dd 0, 0FFFFF000h, 3FFFh,      0, 80001000h, 3FFFh       ; a tie at 24 bits
    dd 0, 0, 3FFFh,               0, 80000000h, 3FFFh       ; an unnormal: IE
    dd 0AAAAAAAAh, 0AAAAAAAAh, 43FFh,  55555555h, 0D5555555h, 0C3FEh   ; long runs
    dd 89ABCDEFh, 0F0000000h, 3FFFh,  12345678h, 9ABCDEF0h, 3FFFh      ; inexact at every precision
