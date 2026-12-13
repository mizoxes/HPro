; tb/core/cpl_checks.asm: M6c4's checks of CPL against the model at every retirement (`make core_system`, 8 buses),
; through HSoC's testlib. At ring 3 with IOPL 0: CPL 0's instructions refused with #GP(0) (HLT, LGDT, LIDT, LTR,
; CLTS, INVD, WBINVD, MOV to and from CRn, DRn and TRn, CR1 and TR0 too: the check before their #UD; INVLPG),
; LGDT's and INVLPG's register forms #UD (theirs first); IOPL's (IN, OUT, CLI, STI, INS and OUTS) refused, REP INS
; and OUTS not with ECX 0, then with ECX 2 (ECX and EDI kept); POPF, POPFW and IRET keeping IOPL and IF. At ring 3
; with IOPL 3: IOPL's run, REP INS too; POPF writes IF but not IOPL. At ring 2 with IOPL 2 and 1: CLI runs, then
; is refused; HLT refused. At ring 0: POPF writes IOPL and IF. Then a RETF out with no redirect (its target
; the return stack's) and CLI right after it, refused; an INT in (predicted inward: no flush) to a handler whose
; first instruction is CLI, which runs: CPL's change refetches. Then a RETF out to code whose descriptor isn't
; yet accessed: the ring change's long form sets its A bit.
    INCLUDE "testlib.inc"

CODE2   EQU     88h + 2                 ; ring 2 code, flat
FRESH3  EQU     90h + 3                 ; ring 3 code, flat, its descriptor not yet accessed

; to an outer level by IRETD with `flags`
IRET_TO MACRO   ss_sel, esp_value, flags, cs_sel, target
        push    ss_sel
        push    esp_value
        push    flags
        push    cs_sel
        push    OFFSET target
        iretd
        ENDM
; back to ring 0 (to_ring0, at `label`)
BACK0   MACRO   label, n
        mov     ax, DATA3
        mov     ds, ax
        mov     dword ptr [resume0], OFFSET label
        int     21h
        FAIL    n
label:
        ENDM
; IRET's or POPF's flags at the level it runs: EFLAGS's IOPL and IF after it, against `expected`
FLAGS_ARE MACRO expected, n
        pushfd
        pop     eax
        and     eax, 3200h
        cmp     eax, expected
        CHECK   e, n
        ENDM

tests:
        mov     esi, OFFSET gdt
        mov     edi, OFFSET gdt2
        mov     ecx, (gdt_end - gdt) / 4
        rep movsd
        lgdt    fword ptr [gdt2_pointer]
        mov     dword ptr [tss + 20], 68000h    ; ESP2, SS2
        mov     dword ptr [tss + 24], DATA2
        SET_GATE 21h, to_ring0
        SET_GATE 22h, cli_to_ring0

; ---- 1-49: ring 3, IOPL 0 ----
        IRET_TO DATA3, STACK3_TOP, 0002h, CODE3, r3_iopl0
r3_iopl0:
        mov     ax, DATA3
        mov     ds, ax
        mov     es, ax
        TRY     c1
        hlt
        CATCH   c1, 13, 0, 1
        TRY     c2
        lgdt    fword ptr [gdt2_pointer]
        CATCH   c2, 13, 0, 2
        TRY     c3
        lidt    fword ptr [idt_pointer]
        CATCH   c3, 13, 0, 3
        mov     ax, TSSSEL
        TRY     c4
        ltr     ax
        CATCH   c4, 13, 0, 4
        TRY     c5
        ltr     word ptr [selector_word]
        CATCH   c5, 13, 0, 5
        TRY     c6
        clts
        CATCH   c6, 13, 0, 6
        TRY     c7
        invd
        CATCH   c7, 13, 0, 7
        TRY     c8
        wbinvd
        CATCH   c8, 13, 0, 8
        TRY     c9
        mov     eax, cr0
        CATCH   c9, 13, 0, 9
        TRY     c10
        mov     cr3, eax
        CATCH   c10, 13, 0, 10
        TRY     c11
        DB      0Fh, 20h, 0C8h                  ; MOV EAX, CR1 (#UD at CPL 0)
        CATCH   c11, 13, 0, 11
        TRY     c12
        DB      0Fh, 21h, 0C0h                  ; MOV EAX, DR0
        CATCH   c12, 13, 0, 12
        TRY     c13
        DB      0Fh, 23h, 0F8h                  ; MOV DR7, EAX
        CATCH   c13, 13, 0, 13
        TRY     c14
        DB      0Fh, 24h, 0C0h                  ; MOV EAX, TR0 (#UD at CPL 0)
        CATCH   c14, 13, 0, 14
        TRY     c15
        DB      0Fh, 26h, 0D8h                  ; MOV TR3, EAX
        CATCH   c15, 13, 0, 15
        TRY     c16
        DB      0Fh, 01h, 38h                   ; INVLPG [EAX]
        CATCH   c16, 13, 0, 16
        TRY     c17
        DB      0Fh, 01h, 0D0h                  ; LGDT's register form: #UD first
        CATCH   c17, 6, -1, 17
        TRY     c18
        DB      0Fh, 01h, 0F8h                  ; INVLPG's register form: #UD first
        CATCH   c18, 6, -1, 18
        TRY     c19
        in      al, 60h
        CATCH   c19, 13, 0, 19
        mov     dx, 80h
        TRY     c20
        in      eax, dx
        CATCH   c20, 13, 0, 20
        TRY     c21
        out     80h, al
        CATCH   c21, 13, 0, 21
        TRY     c22
        out     dx, ax
        CATCH   c22, 13, 0, 22
        TRY     c23
        cli
        CATCH   c23, 13, 0, 23
        TRY     c24
        sti
        CATCH   c24, 13, 0, 24
        mov     edi, OFFSET buffer
        mov     esi, OFFSET buffer
        TRY     c25
        insb
        CATCH   c25, 13, 0, 25
        TRY     c26
        outsd
        CATCH   c26, 13, 0, 26
        TRY     c27
        DB      66h, 6Fh                        ; OUTSW
        CATCH   c27, 13, 0, 27
        xor     ecx, ecx                        ; REP with ECX 0: nothing, no fault
        rep insb
        rep outsw
        cmp     edi, OFFSET buffer
        CHECK   e, 28
        mov     ecx, 2                          ; ... with ECX 2: #GP(0), ECX and EDI kept
        TRY     c29
        rep insd
        CATCH   c29, 13, 0, 29
        cmp     ecx, 2
        CHECK   e, 30
        cmp     edi, OFFSET buffer
        CHECK   e, 31
        mov     ecx, 3
        TRY     c32
        rep outsb
        CATCH   c32, 13, 0, 32
        pushfd                                  ; POPF: IOPL and IF kept
        pop     eax
        or      eax, 3200h
        push    eax
        popfd
        FLAGS_ARE 0, 33
        push    3200h                           ; POPFW the same (its word the dword's low)
        DB      66h, 9Dh
        add     esp, 2
        FLAGS_ARE 0, 34
        pushfd                                  ; IRET at the same level: the same
        pop     eax
        or      eax, 3200h
        push    eax
        push    CODE3
        push    OFFSET r3_iret
        iretd
r3_iret:
        FLAGS_ARE 0, 35
        BACK0   r0_iopl0, 36

; ---- 50-69: ring 3, IOPL 3 ----
        IRET_TO DATA3, STACK3_TOP, 3002h, CODE3, r3_iopl3
r3_iopl3:
        mov     ax, DATA3
        mov     ds, ax
        mov     es, ax
        in      al, 60h
        mov     dx, 80h
        in      ax, dx
        out     80h, al
        out     dx, eax
        cli
        sti
        cli
        mov     edi, OFFSET buffer
        mov     esi, OFFSET buffer
        insb
        outsb
        mov     ecx, 2
        rep insd
        cmp     ecx, 0
        CHECK   e, 50
        mov     ecx, 2
        rep outsw
        pushfd                                  ; POPF: IF written (CPL 3 <= IOPL 3), IOPL kept
        pop     eax
        and     eax, NOT 3000h
        or      eax, 0200h
        push    eax
        popfd
        FLAGS_ARE 3200h, 51
        pushfd
        pop     eax
        and     eax, NOT 0200h
        push    eax
        popfd
        FLAGS_ARE 3000h, 52
        BACK0   r0_iopl3, 53

; ---- 70-79: ring 2, IOPL 2 then 1 ----
        IRET_TO DATA2, 68000h, 2002h, CODE2, r2
r2:
        mov     ax, DATA3                       ; (DS nulled: DPL 0 below 2)
        mov     ds, ax
        cli
        sti
        TRY     c70
        hlt
        CATCH   c70, 13, 0, 70
        pushfd                                  ; POPF at ring 2: IOPL kept (2), IF written
        pop     eax
        and     eax, NOT 3200h
        or      eax, 1000h
        push    eax
        popfd
        FLAGS_ARE 2000h, 71
        BACK0   r0_iopl2, 72
        IRET_TO DATA2, 68000h, 1002h, CODE2, r2_iopl1
r2_iopl1:
        mov     ax, DATA3
        mov     ds, ax
        TRY     c73
        cli
        CATCH   c73, 13, 0, 73
        BACK0   r0_iopl1, 74

; ---- 80-89: ring 0: POPF writes IOPL and IF ----
        pushfd
        pop     eax
        or      eax, 3200h
        push    eax
        popfd
        FLAGS_ARE 3200h, 80
        push    0002h
        popfd
        FLAGS_ARE 0, 81
        mov     ax, DATA3                       ; 82-83: a RETF out to the address the return stack predicts (no
        mov     ds, ax                          ; redirect): the CLI after it decoded at CPL 3, refused (IOPL 0)
        TRY     c82
        call    retf_out
        cli
        CATCH   c82, 13, 0, 82
        mov     dword ptr [resume0], OFFSET r0_fresh   ; 83: INT 22h in, its handler's CLI at CPL 0
        int     22h
        FAIL    83
r0_fresh:
        mov     dword ptr [return_code], FRESH3   ; 84-85: RETF out to FRESH3, its descriptor's A bit set
        call    retf_out
        BACK0   r0_end, 84
        test    byte ptr [gdt2 + 90h + 5], 1
        CHECK   nz, 85
        PASS

; at ring 3 at the CALL's return address, in `return_code`, by RETF
retf_out:
        pop     eax
        push    DATA3
        push    STACK3_TOP
        push    dword ptr [return_code]
        push    eax
        retf

; at ring 0 from an inner-level INT 21h (22h: CLI first) on at `resume0` with the ring 0 segments
cli_to_ring0:
        cli
to_ring0:
        mov     ax, DATA0
        mov     ds, ax
        mov     es, ax
        mov     esp, STACK0_TOP
        jmp     dword ptr [resume0]

        .DATA
        ALIGN   8
gdt2    DB      gdt_end - gdt DUP (0)           ; testlib's, copied
        DD      0000FFFFh, 00CFDA00h            ; 88 ring 2 code
        DD      0000FFFFh, 00CFFA00h            ; 90 ring 3 code, not accessed
gdt2_end:
gdt2_pointer DW gdt2_end - gdt2 - 1
        DD      gdt2
selector_word DW TSSSEL
        ALIGN   4
resume0 DD      0
return_code DD  CODE3
buffer  DB      64 DUP (0)
        .CODE
