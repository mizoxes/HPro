; x87_assist: M5a3c's assist (step4_plan.md M5) against the model at every retirement: FLD m64, FST(P) m64,
; FLD m80 and FSTP m80 at addresses 1, 2 and 3 past a dword (each taking the assist: its instruction fetched
; again in its long form, of dwords), read back by integer loads and by aligned FLDs; FST m64's rounding and its
; flags from the long form's two halves; across a line; after a prefix alone (a segment override and 66h before
; it); paired after an instruction and before one (each given alone); in a loop (the assist each time); FDP from
; the long forms' addresses.
    fninit
    mov edi, 1501h
    mov ecx, 3
each_offset:
    fldpi                                  ; m64: stored, loaded, read back
    fst qword ptr [edi]
    fld qword ptr [edi]
    fstp qword ptr [edi+10h]
    mov eax, dword ptr [edi+10h]
    mov edx, dword ptr [edi+14h]
    fldl2e                                 ; FST m64 rounding: PE, C1 from either half
    fchs
    fstp qword ptr [edi+20h]
    fnstsw ax
    mov ebx, dword ptr [edi+20h]
    fstp tbyte ptr [edi+30h]               ; m80: stored, loaded, read back
    fld tbyte ptr [edi+30h]
    fstp tbyte ptr [edi+40h]
    mov eax, dword ptr [edi+40h]
    mov edx, dword ptr [edi+44h]
    movzx ebx, word ptr [edi+48h]
    fld qword ptr [edi+20h]
    fld tbyte ptr [edi+40h]
    fstp st(0)
    fstp st(0)
    fnclex
    inc edi
    dec ecx
    jnz each_offset

    ; across a line: m64 from 2 below a line's end, m80 from 6 below the next
    mov edi, 160Eh
    fldlg2
    fst qword ptr [edi]
    fstp tbyte ptr [edi+12h]
    fld qword ptr [edi]
    fld tbyte ptr [edi+12h]
    mov eax, dword ptr [edi]
    mov edx, dword ptr [edi+4]
    movzx ebx, word ptr [edi+1Ah]

    ; after a prefix alone (the assist's instruction the first but the prefixes), paired with its neighbours
    mov edi, 1702h
    db 3Eh, 66h                            ; DS, 66h, then FSTP m64
    fstp qword ptr [edi]
    add eax, 1
    fld qword ptr [edi]
    add eax, 1
    db 3Eh                                 ; DS, then FLD m80 (of the stack's two)
    fstp tbyte ptr [edi+10h]
    fld tbyte ptr [edi+10h]
    mov eax, dword ptr [edi+10h]

    ; in a loop: the assist each time, the aligned load beside it
    mov ecx, 8
    mov esi, 1803h
    mov edi, 1810h
again:
    fld qword ptr [edi]
    fstp qword ptr [esi]
    fld qword ptr [esi]
    fstp qword ptr [edi]
    dec ecx
    jnz again
    mov eax, dword ptr [esi]
    mov edx, dword ptr [esi+4]

    ; FDP: the last long form's address
    fld qword ptr [edi+3]
    hlt
