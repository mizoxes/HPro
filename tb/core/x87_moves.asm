; x87_moves: M5a1's x87 instructions, the register forms that move values (step4_plan.md M5),
; against the model at every retirement: the constants under each rounding control, FLD ST(i),
; FST(P) ST(i), FXCH, FCHS, FABS, FFREE (C1 cleared), FINCSTP, FDECSTP, FNOP, FNCLEX, FNINIT, FNSTSW AX
; (its value at commit, then used at once); then a loop whose branch mispredicts now and then
; (a resteer: the decoders hold the x87 instructions after it until it retires), with FXCH,
; FLD ST(i), FCHS and FSTP ST(i) in its body; FNSTSW's value used at once in a tight loop; and a
; mispredicted branch whose wrong path changes the stack just before the right path's x87 code.
    fninit
    fld1
    fldpi
    fldl2e
    fxch st(2)
    fld st(1)
    fchs
    fabs
    fchs
    fldz
    fldl2t
    fldlg2
    fldln2                      ; eight: the stack is full
    fnstsw ax
    mov ebx, eax
    add ebx, eax                ; (AX straight from FNSTSW's commit)
    fstp st(3)
    fst st(5)
    fxch st(4)
    ffree st(6)
    mov dword ptr [1D00h], 0B7Fh  ; FFREE clears C1: set first by a product rounded up (RC up)
    fldcw word ptr [1D00h]
    fstp st(0)
    fldpi
    fmul st, st(0)
    ffree st(5)
    fnstsw word ptr [1D04h]     ; (kept: the testbench compares once a clock)
    fincstp
    fdecstp
    fnop
    fxch st(1)
    fnstsw ax
    fnclex
    fstp st(0)
    fstp st(0)
    fstp st(1)
    fnstsw ax
    shr eax, 11
    and eax, 7
    fninit                      ; the stack empty again, every register's bits kept

    fldpi
    fld1
    fldz
    mov ecx, 60
    mov edx, 1
again:
    fxch st(1)
    fld st(2)
    fchs
    fxch st(2)
    fstp st(3)
    imul edx, edx, 13           ; a branch on a scrambled value: mispredicted now and then
    add edx, 7
    test edx, 4
    jz skip
    fxch st(2)
    fabs
skip:
    fnstsw ax
    dec ecx
    jnz again
    fninit

    ; FNSTSW's value used at once, in a tight loop (its consumers wait for its commit's wakeup)
    fld1
    mov ecx, 20
status:
    fchs
    fnstsw ax
    mov ebx, eax
    add ebx, eax
    add edx, ebx
    dec ecx
    jnz status
    fninit

    ; the stack after a resteer: the path past a mispredicted branch changes it (FINCSTP, FXCH, FDECSTP) before
    ; the right path's x87 instructions decode, and an older divide keeps the branch from retiring long after it
    ; resteers; four different values, so a wrong name shows
    fld1
    fldpi
    fldl2e
    fldlg2
    mov ecx, 60
    mov esi, 5
    mov ebp, 7
turns:
    mov eax, 12345
    xor edx, edx
    div ebp
    imul esi, esi, 13
    add esi, 7
    test esi, 8
    jz right
    fincstp
    fxch st(2)
    fdecstp
right:
    fxch st(1)
    fchs
    dec ecx
    jnz turns
    fninit
    jmp $
