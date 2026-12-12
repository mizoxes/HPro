; x87_stores: M5a2b's stores (step4_plan.md M5) against the model at every retirement: FST and FSTP m32 of
; values at each rounding edge (ties, the denormals and tininess after rounding, overflow to infinity or the
; largest), under every RC, and FST m64 of 64-bit values (the constants), each read back by integer loads;
; FST straight after FCHS (its value from the x87 port's write stage), after FLD m32 (the load's), after a
; load that misses; FNSTCW, FNSTSW m16; a store forwarded to an integer load and to FLD m32; FST m64
; forwarded to FLD m64, integer loads of it, and FLD m64 overlapping it or a narrower store (not forwarded);
; stores across a line; FDP from the stores' addresses.
    fninit
    mov edi, 1200h
    mov ebp, 0
each_rc:
    mov eax, ebp
    shl eax, 10
    or eax, 037Fh
    mov dword ptr [edi+60h], eax
    fldcw word ptr [edi+60h]
    mov esi, OFFSET doubles
    mov ecx, 17
each_value:
    fnclex                                 ; (each value's flags its own: they are sticky)
    fld qword ptr [esi]
    fst dword ptr [edi]
    fchs
    fstp dword ptr [edi+4]
    mov eax, dword ptr [edi]
    mov edx, dword ptr [edi+4]
    fldpi
    fst qword ptr [edi+8]
    fchs
    fstp qword ptr [edi+10h]
    mov ebx, dword ptr [edi+8]
    mov eax, dword ptr [edi+0Ch]
    mov edx, dword ptr [edi+14h]
    fldl2t
    fstp dword ptr [edi+18h]
    mov ebx, dword ptr [edi+18h]
    add esi, 8
    dec ecx
    jnz each_value
    fnclex
    inc ebp
    cmp ebp, 4
    jnz each_rc
    fninit

    ; FST after FLD m32 (the load's value), after FCHS (the x87 port's), after a load that misses
    mov ebx, 1300h
    mov dword ptr [ebx], 3FAAAAABh
    fld dword ptr [ebx]
    fstp qword ptr [ebx+8]
    mov eax, dword ptr [ebx+8]
    mov edx, dword ptr [ebx+0Ch]
    fldl2e
    fchs
    fst dword ptr [ebx+10h]
    fabs
    fstp qword ptr [ebx+18h]
    mov eax, dword ptr [ebx+10h]
    mov edx, dword ptr [ebx+1Ch]
    mov esi, OFFSET lines
    mov ecx, 8
each_line:
    fld dword ptr [esi]
    fstp dword ptr [esi+4]
    mov eax, dword ptr [esi+4]
    add esi, 32
    dec ecx
    jnz each_line

    ; FNSTCW; FNSTSW m16 with flags set (PE from FST of pi as a single); integer loads read them
    fldcw word ptr [cw_up]
    fnstcw word ptr [ebx+20h]
    movzx eax, word ptr [ebx+20h]
    fldpi
    fst dword ptr [ebx+24h]
    fnstsw word ptr [ebx+28h]
    movzx edx, word ptr [ebx+28h]
    fnclex

    ; forwarded: FST m32 to an integer load and to FLD m32; FST m64 then FLD m64 and the halves (an eight-byte
    ; store's bytes wait for its write); stores across a line (16 bytes); FDP from several address forms
    fst dword ptr [ebx+30h]
    mov eax, dword ptr [ebx+30h]
    fld dword ptr [ebx+30h]
    fst qword ptr [ebx+38h]
    fld qword ptr [ebx+38h]
    mov eax, dword ptr [ebx+38h]
    mov edx, dword ptr [ebx+3Ch]
    fld qword ptr [ebx+3Ch]                ; (overlapping the eight-byte store, not covered: it waits)
    fst dword ptr [ebx+44h]
    fld qword ptr [ebx+40h]                ; (over a four-byte store: it waits)
    fstp st(0)
    fstp st(0)
    fst dword ptr [ebx+4Eh]
    fst qword ptr [ebx+5Ch]
    mov eax, dword ptr [ebx+4Eh]
    mov edx, dword ptr [ebx+60h]
    mov ecx, 3
    fst dword ptr [ebx+ecx*4+40h]
    fstp qword ptr [ecx*8+1380h]
    fninit
    jmp $

    align 4
cw_up:
    dw 0B7Fh
    align 4
doubles:
    dd 10000000h, 3FF00000h
    dd 30000000h, 3FF00000h
    dd 1FFFFFFFh, 3FF00000h
    dd 10000001h, 3FF00000h
    dd 2777579Ch, 37C16C26h
    dd 0F0000000h, 380FFFFFh
    dd 0E8000000h, 380FFFFFh
    dd 00000000h, 36900000h
    dd 00000000h, 47F00000h
    dd 0F0000000h, 47EFFFFFh
    dd 0E0000000h, 47EFFFFFh
    dd 00000000h, 7FF00000h
    dd 00000123h, 7FF80000h
    dd 00000000h, 00000000h
    dd 55555555h, 3FD55555h
    dd 00000001h, 00000000h
    dd 0FFFFFFFFh, 7FEFFFFFh
    align 32
lines:
    dd 40490FDBh, 0, 0, 0, 0, 0, 0, 0
    dd 40590FDBh, 0, 0, 0, 0, 0, 0, 0
    dd 40690FDBh, 0, 0, 0, 0, 0, 0, 0
    dd 40790FDBh, 0, 0, 0, 0, 0, 0, 0
    dd 40890FDBh, 0, 0, 0, 0, 0, 0, 0
    dd 40990FDBh, 0, 0, 0, 0, 0, 0, 0
    dd 40A90FDBh, 0, 0, 0, 0, 0, 0, 0
    dd 40B90FDBh, 0, 0, 0, 0, 0, 0, 0
