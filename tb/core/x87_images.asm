; x87_images: M5d4's images (step4_plan.md M5d4), FNSTENV, FLDENV, FNSAVE and FRSTOR, 32- and 16-bit (66h),
; against the model at every retirement (the state, FCS and FDS among it, and the memory): a stack of every
; tag class stored, its words read back; FNSTENV's masks; FNSAVE's FNINIT; FRSTOR's registers in their slots
; under another TOP, with empty ones, then used (a push onto a full one, a read of an empty one); FLDENV's TOP,
; tags, flags and pointers (FOP's high bits dropped; FCS and FDS kept until an x87 instruction's own); ES and
; B derived from a loaded status word; an image stored and loaded at once (forwarded), across a line, and
; not 4-aligned (FRSTOR's windows then take the assist); FNSTENV straight after FNSAVE; FRSTOR after FRSTOR,
; and before a taken jump.
    fninit
    mov edi, 1400h

    ; a stack of every tag class (valid, zero, special: a denormal, a pseudo-denormal, an infinity, a NaN), C3
    ; to C0 and masked flags set, the pointers an FADD m32's; FNSTENV, its words read back
    fld tbyte ptr [denormal]
    fld tbyte ptr [infinity]
    fld tbyte ptr [nan]
    fld tbyte ptr [pseudo_denormal]
    fldz
    fldpi
    fld1
    fadd dword ptr [one]
    fcom st(1)
    fld1
    fdiv st, st(3)                         ; (ZE: 1 / 0)
    fnstenv [edi]
    mov eax, dword ptr [edi]
    mov ebx, dword ptr [edi+4]
    mov ecx, dword ptr [edi+8]
    mov edx, dword ptr [edi+0Ch]
    mov esi, dword ptr [edi+10h]
    mov eax, dword ptr [edi+14h]
    mov ebx, dword ptr [edi+18h]
    fnstcw word ptr [edi+20h]              ; (every exception masked)
    fldenv [edi]                           ; (and back)
    fnstsw ax

    ; FNSAVE (then FNINIT's state), FRSTOR, the values used; the same in the 16-bit format
    fnsave [edi+40h]
    fnstsw ax
    fld1
    frstor [edi+40h]
    fadd st, st(1)
    fxch st(4)
    fnsavew [edi+100h]
    frstorw [edi+100h]                     ; (forwarded: just stored)
    fsub st, st(2)
    fnstenvw [edi+180h]
    fldenvw [edi+180h]
    mov eax, dword ptr [edi+180h]
    mov ebx, dword ptr [edi+18Ch]

    ; FRSTOR of a written image: TOP 5, three registers empty, every flag and code; then a push onto a full
    ; register and a read of an empty one (masked: the indefinite)
    frstor [restored]
    fnstsw ax
    fld st(1)
    fld1
    fld1
    fstp st(0)
    fstp st(0)
    fstp st(0)
    fstp st(0)
    fstp st(0)
    fadd st, st(1)
    fnsave [edi+200h]
    mov eax, dword ptr [edi+208h]

    ; FLDENV of a written environment: TOP 2, a tag word with valid ones empty, FOP's high bits, FCS and FDS;
    ; a control instruction keeps the pointers, an x87 instruction's register form takes FIP, FOP and FCS, a
    ; memory form's FDP and FDS
    fninit
    fldpi
    fldl2e
    fldl2t
    fldenv [environment]
    fnstenv [edi+280h]
    fnstcw word ptr [edi+2A0h]
    fnstenv [edi+2C0h]
    fldenv [environment]
    fld st(0)
    fnstenv [edi+2E0h]
    fstp dword ptr [edi+300h]
    fnstenv [edi+2E0h]
    fldenvw [environment16]
    fnstenvw [edi+310h]

    ; ES and B from a loaded status word: none with the flag masked, both with it unmasked; FNSTENV masks it
    ; again (and clears them)
    fldenv [pending_masked]
    fnstsw ax
    fldenv [pending_unmasked]
    fnstsw ax
    fnstenv [edi+340h]
    fnstsw ax
    fnclex

    ; FNSTENV straight after FNSAVE: the control word FNSAVE's FNINIT left (not the one before it)
    fldcw word ptr [rounding_up]
    fnsave [edi+380h]
    fnstenvw [edi+3A0h]
    fldcw word ptr [rounding_up]
    fnsave [edi+380h]
    fnstenv [edi+3A0h]

    ; images not 4-aligned, across a line (64 bytes): stored, loaded back, stored again
    fninit
    fldpi
    fld1
    fldz
    fnsave [edi+3C3h]
    frstor [edi+3C3h]
    fnsavew [edi+433h]
    frstorw [edi+433h]
    fnstenv [edi+4BDh]
    fldenv [edi+4BDh]
    fnstenvw [edi+4F9h]
    fldenvw [edi+4F9h]
    faddp st(1), st
    fnsave [edi+500h]
    frstor [edi+500h]
    fnsave [edi+602h]                      ; (2 past a dword; then 1 past one, 16-bit)
    frstor [edi+602h]
    fnsavew [edi+681h]
    frstorw [edi+681h]

    ; FRSTOR straight after FRSTOR, then FLDENV; FRSTOR then a jump taken before the next x87 instruction
    frstor [restored]
    frstor [edi+602h]
    fldenv [environment]
    fninit
    frstor [restored]
    jmp short restored_stack
    nop
restored_stack:
    fld st(2)
    fnsave [edi+700h]
    hlt

one:
    dd 3F800000h
rounding_up:
    dw 0A7Fh
denormal:
    dd 1, 0
    dw 0
infinity:
    dd 0, 80000000h
    dw 7FFFh
nan:
    dd 0, 0C0000000h
    dw 0FFFFh
pseudo_denormal:                           ; (exponent 0, the integer bit 1)
    dd 0, 80000000h
    dw 0
restored:                                  ; CW 037Fh; SW: B, C3, TOP 5, C2 C1 C0, ES, SF and every flag; the
    dd 037Fh, 0EFFFh, 03AFh, 12345678h, 07FF0123h, 9ABCDEF0h, 4567h   ; tags: slots 5 to 7 valid, 0, 1, 4
    dd 0, 80000000h                        ; empty, 2 and 3 special; FIP, FCS and FOP 7FFh, FDP, FDS
    dw 3FFFh                               ; ST(0): 1
    dd 0, 0C0000000h
    dw 4000h                               ; ST(1): 3
    dd 0, 0A0000000h
    dw 0C001h                              ; ST(2): -5
    dd 0, 0
    dw 0                                   ; ST(3): slot 0, empty
    dd 0, 0
    dw 0                                   ; ST(4): slot 1, empty
    dd 0, 0C0000000h
    dw 7FFFh                               ; ST(5): slot 2, a QNaN
    dd 1, 0
    dw 0                                   ; ST(6): slot 3, a denormal
    dd 0, 0
    dw 0                                   ; ST(7): slot 4, empty
environment:                               ; CW 037Ah (ZE and IE unmasked: neither set); SW: C3, TOP 2, C1, PE;
    dd 0FFFF037Ah, 0FFFF5220h, 0FFFF03CFh, 0CAFEF00Dh, 0FFFF1234h, 0BEEF0000h, 0FFFF5678h   ; tags: slots 2 and
                                           ; 5 to 7 full; FOP's high bits dropped, FCS 1234h, FDS 5678h (the
                                           ; upper halves ignored)
environment16:                             ; the 16-bit format: TOP 3, slots 6 and 7 full; FIP, FCS, FDP, FDS
                                           ; a word each (FOP 0)
    dw 037Fh, 1800h, 0FFFh, 0BEEFh, 1111h, 2222h, 3333h
pending_masked:                            ; ZE set, masked; B and ES loaded set
    dd 037Fh, 8084h, 0FFFFh, 0, 0, 0, 0
pending_unmasked:                          ; ZE set, unmasked; B and ES loaded clear
    dd 037Bh, 0004h, 0FFFFh, 0, 0, 0, 0
