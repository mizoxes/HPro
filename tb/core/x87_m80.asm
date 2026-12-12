; x87_m80: M5a3b's FLD m80 and FSTP m80 (step4_plan.md M5) against the model at every retirement: each
; class of m80 (normal, zero, infinity, the denormals, the NaNs and the unsupported encodings, of either
; sign) loaded and stored again exactly, read back by integer loads, with the status word (neither raises);
; FLD m80 to FST m64 and FLD m64 to FSTP m80 (the register format between); FSTP m80 forwarded to FLD m80
; (its eight bytes and its word); a loaded value's join straight into FCHS; m80 across a line; FDP from
; FLD m80's and FSTP m80's addresses.
    fninit
    mov edi, 1400h
    mov esi, OFFSET values
    mov ecx, 12
each_value:
    fnclex
    fld tbyte ptr [esi]
    fstp tbyte ptr [edi]
    fnstsw ax
    mov ebx, dword ptr [edi]
    mov edx, dword ptr [edi+4]
    movzx eax, word ptr [edi+8]
    fld tbyte ptr [esi]                    ; the register format between: to m64 and back again
    fstp qword ptr [edi+10h]
    fld qword ptr [edi+10h]
    fstp tbyte ptr [edi+20h]
    mov ebx, dword ptr [edi+20h]
    mov edx, dword ptr [edi+24h]
    movzx eax, word ptr [edi+28h]
    add esi, 12
    dec ecx
    jnz each_value
    fninit

    ; FSTP m80 forwarded to FLD m80; the join straight into FCHS; a stack of m80s
    fldpi
    fstp tbyte ptr [edi+40h]
    fld tbyte ptr [edi+40h]
    fchs
    fld tbyte ptr [edi+40h]
    fld tbyte ptr [edi+40h]
    fstp tbyte ptr [edi+50h]
    fstp tbyte ptr [edi+60h]
    fstp tbyte ptr [edi+70h]
    mov ebx, dword ptr [edi+54h]
    mov edx, dword ptr [edi+74h]
    movzx eax, word ptr [edi+78h]

    ; m80 across a line (its eight bytes in one line, its word in the next; then the eight bytes across)
    fldl2t
    fstp tbyte ptr [edi+0B8h]
    fld tbyte ptr [edi+0B8h]
    fstp tbyte ptr [edi+0DCh]
    fld tbyte ptr [edi+0DCh]
    fstp st(0)
    mov ebx, dword ptr [edi+0C0h]
    mov edx, dword ptr [edi+0E0h]
    movzx eax, word ptr [edi+0E4h]

    ; FDP: FLD m80's address, then FSTP m80's
    fld tbyte ptr [edi+0DCh]
    fstp tbyte ptr [edi+100h]
    hlt

    ALIGN 4
values:                                    ; m80s: the significand's dwords, then the sign and exponent
    dd 0, 0C0000000h, 3FFFh                ; 1.5
    dd 0, 0, 8000h                         ; -0
    dd 0, 80000000h, 7FFFh                 ; infinity
    dd 0, 0C0000000h, 0FFFFh               ; the indefinite (a QNaN)
    dd 1, 80000000h, 7FFFh                 ; an SNaN
    dd 1, 0, 7FFFh                         ; a pseudo-NaN
    dd 0, 0, 7FFFh                         ; a pseudo-infinity
    dd 1, 0, 1234h                         ; an unnormal
    dd 1, 0, 8000h                         ; a denormal (negative)
    dd 1, 80000000h, 0                     ; a pseudo-denormal
    dd 0FFFFFFFFh, 0FFFFFFFFh, 7FFEh       ; the largest
    dd 12345678h, 9ABCDEF0h, 0C001h        ; a negative normal
