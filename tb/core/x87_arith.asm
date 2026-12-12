; x87_arith: M5b2's FADD, FSUB and FSUBR (step4_plan.md M5) against the model at every retirement: every
; register form (D8 ST, ST(i); DC ST(i), ST; DE's popping ones) and m32 and m64, under every PC and RC (each
; exception masked), on value pairs of every class (normals near and far apart, cancellation, denormals, zeros
; of either sign, infinities, NaNs, near overflow and underflow); chains of dependent additions; one-clock
; micro-ops beside them (the write stage the adder's take); FST of a sum (from the adder's last stage); FADD
; straight after FLDCW; FADD m32 straight after the store of its operand; an m64 operand not 4-aligned (the
; assist); m32 and m64 denormal operands beside each class (DE but beside a NaN); m32 and m64 SNaNs beside a
; QNaN (the QNaN) and a number.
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
    fadd st, st(1)                         ; D8 C1: a + b
    fld st(2)
    fsub st, st(2)                         ; D8 E2: a - b
    fld st(3)
    fsubr st, st(3)                        ; D8 EB: b - a
    fnstsw ax
    fstp tbyte ptr [1200h]
    fstp tbyte ptr [1210h]
    fstp tbyte ptr [1220h]
    fld st(1)
    fld st(1)
    fadd st(1), st                         ; DC C1: a + b into ST(1)
    fld st(0)
    fsub st(2), st                         ; DC EA: ST(2) - b
    fsubr st(1), st                        ; DC E1: b - ST(1)
    faddp st(2), st                        ; DE C2
    fsubp st(1), st                        ; DE E9
    fld st(0)
    fsubrp st(1), st                       ; DE E1
    fstp tbyte ptr [1230h]
    fst dword ptr [1240h]                  ; m32 and m64 operands
    fst qword ptr [1248h]
    fld st(1)
    fadd dword ptr [1240h]
    fsub qword ptr [1248h]
    fsubr dword ptr [1240h]
    fadd qword ptr [1248h]
    fstp tbyte ptr [1250h]
    fstp st(0)
    fstp st(0)
    add esi, 24
    dec ecx
    jnz each_pair
    inc ebp
    cmp ebp, 16
    jnz each_control
    fninit

    ; a chain of dependent additions, one-clock micro-ops between them, FST of each sum
    fld1
    fldpi
    mov ecx, 20
chain:
    fadd st, st(1)
    fchs
    fadd st, st(1)
    fabs
    fst dword ptr [1300h]
    fsub st, st(1)
    fld st(0)
    fadd st, st(0)
    fstp qword ptr [1308h]
    mov eax, dword ptr [1300h]
    dec ecx
    jnz chain
    fninit

    ; FADD straight after an FLDCW, before it retires (its PC and RC the new control word's: renamed)
    mov dword ptr [1D00h], 007Fh           ; PC 24 bits, to nearest
    mov dword ptr [1E00h], 0F7Fh           ; 64 bits, toward zero
    fldpi
    fldl2e
    fldcw word ptr [1D00h]
    fadd st, st(1)
    fldcw word ptr [1E00h]
    fsub st, st(1)
    fstp tbyte ptr [1430h]
    fninit

    ; FADD m32 straight after the store of its operand; an m64 operand not 4-aligned (its long form)
    fldl2e
    fst dword ptr [1400h]
    fadd dword ptr [1400h]
    fst qword ptr [1409h]
    fadd qword ptr [1409h]
    fsubr qword ptr [1409h]
    fstp tbyte ptr [1420h]

    ; a memory operand a denormal in its format: DE beside a normal, an infinity or zero, none beside a NaN
    ; (the operation's to raise: its load's would not know)
    ; each status word kept in memory (the testbench compares once a clock: the next FNCLEX may retire with it)
    mov dword ptr [1500h], 1               ; the smallest single denormal
    mov dword ptr [1504h], 007FFFFFh       ; ... the largest
    mov dword ptr [1508h], 1               ; the smallest double denormal
    mov dword ptr [150Ch], 0
    mov dword ptr [1510h], 00800000h       ; the smallest single normal
    mov esi, OFFSET beside
    mov edi, 1600h
    mov ecx, 4
each_beside:
    fninit
    fld tbyte ptr [esi]
    fadd dword ptr [1500h]
    fnstsw word ptr [edi]
    fnclex
    fsub qword ptr [1508h]
    fnstsw word ptr [edi+2]
    fnclex
    fmul dword ptr [1504h]
    fnstsw word ptr [edi+4]
    fnclex
    fcom qword ptr [1508h]
    fnstsw word ptr [edi+6]
    fnclex
    fsubr dword ptr [1500h]
    fnstsw word ptr [edi+8]
    fnclex
    fadd dword ptr [1510h]
    fnstsw word ptr [edi+10]
    add edi, 12
    add esi, 12
    dec ecx
    jnz each_beside

    ; an m32 or m64 SNaN beside a QNaN whose significand is smaller than the SNaN's quieted: IE and the QNaN (the
    ; host's: the operation quiets the SNaN, its load leaves it); beside a number: IE and the SNaN quieted
    mov dword ptr [1520h], 7F800001h       ; a single SNaN
    mov dword ptr [1524h], 1               ; a double SNaN
    mov dword ptr [1528h], 7FF00000h
    fninit
    fldz
    fdiv st, st(0)                         ; the indefinite, a QNaN
    fnclex
    fld st(0)
    fadd dword ptr [1520h]
    fnstsw word ptr [1700h]
    fstp tbyte ptr [1702h]
    fnclex
    fld st(0)
    fdiv qword ptr [1524h]
    fnstsw word ptr [170Ch]
    fstp tbyte ptr [170Eh]
    fnclex
    fld1
    fmul dword ptr [1520h]
    fnstsw word ptr [1718h]
    fstp tbyte ptr [171Ah]
    fninit
    hlt
beside:                                    ; m80s: 1.5, infinity, zero, a QNaN
    dd 0, 0C0000000h, 3FFFh
    dd 0, 80000000h, 7FFFh
    dd 0, 0, 0
    dd 0, 0C0000000h, 0FFFFh

    ALIGN 4
pairs:                                     ; a, b: m80s (the significand's dwords, the sign and exponent)
    dd 0, 0C0000000h, 3FFFh,      0, 0A0000000h, 4000h       ; 1.5, 5
    dd 0FFFFFFFFh, 0FFFFFFFFh, 3FFFh,  1, 80000000h, 3FFFh   ; cancellation to a few bits
    dd 12345678h, 9ABCDEF0h, 4010h,  87654321h, 0FEDCBA98h, 3FF0h   ; 32 apart (rounding)
    dd 0, 80000000h, 3FFFh,       0, 80000000h, 0BFFFh      ; 1 - 1: zero's sign by RC
    dd 0, 0, 8000h,               0, 0, 8000h               ; -0 + -0
    dd 1, 0, 0,                   5, 0, 0                   ; denormals
    dd 0, 0C0000000h, 0,          0, 80000000h, 1           ; a pseudo-denormal, the smallest normal
    dd 0, 80000000h, 7FFFh,       0, 80000000h, 0FFFFh      ; inf - inf: IE
    dd 0, 80000000h, 7FFFh,       0, 0C0000000h, 4000h      ; inf + 3
    dd 1, 0C0000000h, 7FFFh,      0, 80000000h, 3FFFh       ; a QNaN
    dd 1, 80000000h, 7FFFh,       2, 0C0000000h, 0FFFFh     ; an SNaN and a QNaN: IE
    dd 0FFFFFFFFh, 0FFFFFFFFh, 7FFEh,  0FFFFFFFFh, 0FFFFFFFFh, 7FFEh   ; overflow by RC
    dd 0, 80000000h, 1,           1, 80000000h, 8001h       ; underflow to a denormal
    dd 89ABCDEFh, 0F0000000h, 3FFFh,  0, 0F0000000h, 3FFFh  ; a tie at 24 and 53 bits
    dd 0, 0, 3FFFh,               0, 80000000h, 3FFFh       ; an unnormal: IE
    dd 0AAAAAAAAh, 0AAAAAAAAh, 43FFh,  55555555h, 0D5555555h, 0C3FEh   ; long runs, apart by one
