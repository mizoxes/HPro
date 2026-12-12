; x87_loads: M5a2a's converted loads (step4_plan.md M5) against the model at every retirement: FLD m32
; and FLD m64 of every class (normals, denormals: DE, zeros, infinities, QNaNs, SNaNs: IE, the extremes),
; m64 at a 4-aligned address that is not 8-aligned; each value used at once (its consumer granted on the
; load's early wakeup); FLDCW's defined bits, and ES and B raised by an FLDCW that unmasks a flag set; FDP from
; several address forms; loads that miss (their consumers' speculative grants cancelled); a store's bytes
; forwarded to FLD m32, an m64 load waiting for the stores before it; loads across a line; a 66h prefix.
    fninit
    mov esi, OFFSET singles
    mov ecx, 14
each_single:
    fld dword ptr [esi]
    fchs
    fstp st(0)
    add esi, 4
    dec ecx
    jnz each_single
    mov esi, OFFSET doubles
    mov ecx, 14
each_double:
    fld qword ptr [esi]
    fabs
    fstp st(0)
    add esi, 8
    dec ecx
    jnz each_double

    ; eight loads fill the stack, then eight pops; FDP from several address forms
    mov esi, OFFSET singles
    mov ecx, 2
    fld dword ptr [esi]
    fld dword ptr [esi+ecx*4]
    fld dword ptr [esi+ecx*4+8]
    fld dword ptr [singles+12]
    fld qword ptr [doubles]
    fld qword ptr [esi+ecx*8+doubles-singles]
    db 66h
    fld dword ptr [esi+4]
    fld qword ptr [doubles+20]
    fxch st(5)
    fstp st(0)
    fstp st(0)
    fstp st(0)
    fstp st(0)
    fstp st(0)
    fstp st(0)
    fstp st(0)
    fstp st(0)

    ; FLDCW: the defined bits kept; the constants rounded by each RC (the flags cleared first: with an
    ; exception unmasked and its flag set, the next waiting instruction would take #MF)
    fnclex
    fldcw word ptr [cw_ones]
    fldpi
    fldcw word ptr [cw_zeros]
    fldl2e
    fldcw word ptr [cw_up]
    fldlg2
    fldcw word ptr [cw_down]
    fldln2
    fninit

    ; ES and B: a flag set (DE, masked), then FLDCW unmasks it; FNSTSW AX reads them, FNCLEX clears them
    fld dword ptr [singles+8]
    fldcw word ptr [cw_unmask_de]
    fnstsw ax
    mov ebx, eax
    fnclex
    fldcw word ptr [cw_default]
    fnstsw ax
    fstp st(0)

    ; loads that miss, each line's first use: the FCHS granted on the load's wakeup is cancelled, then again
    mov esi, OFFSET lines
    mov ecx, 16
each_line:
    fld dword ptr [esi]
    fchs
    fabs
    fstp st(0)
    add esi, 32
    dec ecx
    jnz each_line

    ; a store's bytes forwarded to FLD m32; FLD m64 after two stores into it (it waits for their writes);
    ; loads across a line (16 bytes)
    mov ebx, 1100h
    mov dword ptr [ebx], 40490FDBh
    fld dword ptr [ebx]
    fchs
    mov dword ptr [ebx+4], 3FF00000h
    mov dword ptr [ebx], 0
    fld qword ptr [ebx]
    fchs
    mov dword ptr [ebx+20h], 0BF800000h
    mov dword ptr [ebx+30h], 3FF80000h
    mov dword ptr [ebx+2Ch], 0
    fld dword ptr [ebx+1Eh]
    fld qword ptr [ebx+2Ch]
    fninit
    jmp $

    align 4
singles:
    dd 3FC00000h
    dd 0BF800000h
    dd 00000001h
    dd 80400000h
    dd 007FFFFFh
    dd 00000000h
    dd 80000000h
    dd 7F800000h
    dd 0FF800000h
    dd 7FC00001h
    dd 7F800001h
    dd 0FFBFFFFFh
    dd 7F7FFFFFh
    dd 00800000h
    dd 0                                ; (the doubles 4-aligned, not 8-aligned)
doubles:
    dd 9999999Ah, 3FB99999h
    dd 54442D18h, 0C00921FBh
    dd 00000001h, 00000000h
    dd 0FFFFFFFFh, 800FFFFFh
    dd 00000000h, 00080000h
    dd 00000000h, 00000000h
    dd 00000000h, 80000000h
    dd 00000000h, 7FF00000h
    dd 00000000h, 0FFF00000h
    dd 00000001h, 7FF80000h
    dd 00000001h, 7FF00000h
    dd 0FFFFFFFFh, 7FEFFFFFh
    dd 00000000h, 00100000h
    dd 0FFFFFFFFh, 0FFF7FFFFh
cw_ones:
    dw 0FFFFh
cw_zeros:
    dw 0
cw_up:
    dw 0B7Fh
cw_down:
    dw 077Fh
cw_unmask_de:
    dw 037Dh
cw_default:
    dw 037Fh
    align 32
lines:
    dd 3F800000h, 0, 0, 0, 0, 0, 0, 0
    dd 3F880000h, 0, 0, 0, 0, 0, 0, 0
    dd 3F900000h, 0, 0, 0, 0, 0, 0, 0
    dd 3F980000h, 0, 0, 0, 0, 0, 0, 0
    dd 3FA00000h, 0, 0, 0, 0, 0, 0, 0
    dd 3FA80000h, 0, 0, 0, 0, 0, 0, 0
    dd 3FB00000h, 0, 0, 0, 0, 0, 0, 0
    dd 3FB80000h, 0, 0, 0, 0, 0, 0, 0
    dd 3FC00000h, 0, 0, 0, 0, 0, 0, 0
    dd 3FC80000h, 0, 0, 0, 0, 0, 0, 0
    dd 3FD00000h, 0, 0, 0, 0, 0, 0, 0
    dd 3FD80000h, 0, 0, 0, 0, 0, 0, 0
    dd 3FE00000h, 0, 0, 0, 0, 0, 0, 0
    dd 3FE80000h, 0, 0, 0, 0, 0, 0, 0
    dd 3FF00000h, 0, 0, 0, 0, 0, 0, 0
    dd 3FF80000h, 0, 0, 0, 0, 0, 0, 0
