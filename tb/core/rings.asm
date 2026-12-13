; tb/core/rings.asm: M6c4's ring changes against the model at every retirement (`make core_system`, 8 buses),
; through HSoC's testlib. Outward: IRET and RETF to ring 3, 2 and 1 (IRETD, IRETW, RETF, RETF imm16, RETFW imm16),
; the outer stack's SS and ESP, DS to GS nulled where the outer level may not use them (and kept: conforming code,
; a DPL 3 segment, a null selector), an expand-down outer stack, a conforming code segment at ring 3; the
; descriptors' accessed bits clear (CS's, SS's, both: the ring-change form's long forms) and a GDT not 4-aligned;
; the outward faults (the outer SS null, at another level, of the wrong type or size, not present, outside the
; GDT, TI set; CS at the wrong level, not present, not code; the outer stack read past SS's limit). Inward: INT n from ring 3 and 2 through the TSS's
; stack for level 0 and 1, an exception with and without an error code, each frame logged (old SS, ESP, EFLAGS,
; CS, EIP); then, in ring 3 with conforming handlers for #TS, #SS and #GP, the TSS's stack refused (SS0 null, at
; another level, of the wrong type, not present, outside the GDT; the frame's room: past an expand-up limit, below
; an expand-down one, across 0) or taken (an expand-down stack, a fresh descriptor's accessed bit), and TR's
; limit short of level 1's field.
    INCLUDE "testlib.inc"

STACK3_NP   EQU 88h + 3                 ; ring 3 data, not present
STACK3_RO   EQU 90h + 3                 ; ring 3 data, read-only
STACK3_16   EQU 98h + 3                 ; ring 3 data, B clear
STACK3_DOWN EQU 0A0h + 3                ; ring 3 data, expand-down, base 300000h, limit 0FFFh, B
CODE2       EQU 0A8h + 2                ; ring 2 code, flat
CODE1       EQU 0B0h + 1                ; ring 1 code, flat
DATA1       EQU 0B8h + 1                ; ring 1 data, flat
CODE3_NP    EQU 0C0h + 3                ; ring 3 code, not present
DATA0_B     EQU 0C8h                    ; ring 0 data, flat (its accessed bit first clear)
CODE0_B     EQU 0D0h                    ; ring 0 code, flat (... the same)
TSS_SHORT   EQU 0D8h                    ; the TSS again, limit 0Fh: level 0's field within it, level 1's not
STACK1_TOP  EQU 60000h
STACK2_TOP  EQU 68000h
USER_FLAGS  EQU 3002h                   ; IOPL 3 (OUT at ring 3: the verdict)

; to an outer level by IRETD: SS, ESP, EFLAGS, CS, EIP
IRET_TO MACRO   ss_sel, esp_value, cs_sel, target
        push    ss_sel
        push    esp_value
        push    USER_FLAGS
        push    cs_sel
        push    OFFSET target
        iretd
        ENDM
; back to ring 0 (to_ring0, at `label`), through the TSS's stack
BACK0   MACRO   label, n
        mov     ax, DATA3
        mov     ds, ax
        mov     dword ptr [resume0], OFFSET label
        int     21h
        FAIL    n
label:
        ENDM
; IRETD to ring 3 refused, at ring 0: `vector` with `code`
IRET_FAULT MACRO ss_sel, cs_sel, vector, code, n
        LOCAL   caught
        push    ss_sel
        push    STACK3_TOP
        push    USER_FLAGS
        push    cs_sel
        push    OFFSET r3_never
        TRY     caught
        iretd
        CATCH   caught, vector, code, n
        add     esp, 20
        ENDM
; INT 20h from ring 3 with SS0 `selector`, refused: `vector` with `code` (a conforming handler's, at ring 3)
SS0_FAULT MACRO selector, vector, code, n
        LOCAL   caught
        mov     dword ptr [tss + 8], selector
        TRY     caught
        int     20h
        CATCH   caught, vector, code, n
        ENDM
; clears a descriptor's accessed bit (at ring 0)
FRESH   MACRO   selector
        and     byte ptr [gdt2 + (selector AND 0FFF8h) + 5], 0FEh
        ENDM

tests:
        mov     esi, OFFSET gdt                 ; testlib's GDT and ours after it
        mov     edi, OFFSET gdt2
        mov     ecx, (gdt_end - gdt) / 4
        rep movsd
        mov     eax, OFFSET tss                 ; TSS_SHORT's base
        mov     word ptr [gdt2 + TSS_SHORT + 2], ax
        shr     eax, 16
        mov     byte ptr [gdt2 + TSS_SHORT + 4], al
        mov     byte ptr [gdt2 + TSS_SHORT + 7], ah
        lgdt    fword ptr [gdt2_pointer]
        mov     dword ptr [tss + 12], STACK1_TOP   ; ESP1, SS1, ESP2, SS2
        mov     dword ptr [tss + 16], DATA1
        mov     dword ptr [tss + 20], STACK2_TOP
        mov     dword ptr [tss + 24], DATA2
        SET_GATE 21h, to_ring0
        SET_GATE 22h, ring1_handler
        mov     word ptr [idt + 22h * 8 + 2], CODE1 AND 0FFF8h
        SET_GATE 24h, returning_handler
        mov     word ptr [idt + 24h * 8 + 2], CODE0_B

; ---- 1-19: outward, and back ----
        mov     ax, DATA0                       ; DS nulled (DPL 0), ES kept (DPL 3), FS kept (conforming code),
        mov     ds, ax                          ; GS kept (a null selector)
        mov     ax, DATA3
        mov     es, ax
        mov     ax, CONF0
        mov     fs, ax
        mov     ax, 3
        mov     gs, ax
        IRET_TO DATA3, STACK3_TOP, CODE3, r3_first   ; (CS's and SS's accessed bits clear: both long)
r3_first:
        mov     ax, ds
        cmp     ax, 0
        CHECK   e, 1
        mov     ax, es
        cmp     ax, DATA3
        CHECK   e, 2
        mov     ax, fs
        cmp     ax, CONF0
        CHECK   e, 3
        mov     ax, gs
        cmp     ax, 3
        CHECK   e, 4
        BACK0   r0_first, 5
        mov     ax, DATA2                       ; FS nulled (DPL 2 below 3); DS kept (DPL 3)
        mov     fs, ax
        mov     ax, DATA3
        mov     ds, ax
        IRET_TO DATA3, STACK3_TOP, CODE3, r3_second   ; (both accessed: the short ring-change form)
r3_second:
        mov     ax, fs
        cmp     ax, 0
        CHECK   e, 6
        mov     ax, ds
        cmp     ax, DATA3
        CHECK   e, 7
        BACK0   r0_second, 8
        push    DATA3                           ; RETF: SS, ESP, CS, EIP
        push    STACK3_TOP - 40h
        push    CODE3
        push    OFFSET r3_retf
        retf
r3_retf:
        BACK0   r0_retf, 9
        push    DATA3                           ; RETF 8: the outer ESP 8 above the one popped
        push    STACK3_TOP - 80h
        push    11111111h
        push    22222222h
        push    CODE3
        push    OFFSET r3_retf8
        retf    8
r3_retf8:
        mov     eax, esp
        cmp     eax, STACK3_TOP - 78h
        CHECK   e, 10
        BACK0   r0_retf8, 11
        sub     esp, 10                         ; IRETW: IP, CS, FLAGS, SP, SS
        mov     eax, OFFSET r3_iretw
        mov     [esp], ax
        mov     word ptr [esp + 2], CODE3
        mov     word ptr [esp + 4], USER_FLAGS
        mov     word ptr [esp + 6], 0FFF0h
        mov     word ptr [esp + 8], DATA3
        DB      66h, 0CFh
r3_iretw:
        mov     eax, esp
        cmp     eax, 0FFF0h
        CHECK   e, 12
        BACK0   r0_iretw, 13
        sub     esp, 12                         ; RETFW 4: IP, CS, 4 bytes, SP, SS
        mov     eax, OFFSET r3_retfw
        mov     [esp], ax
        mov     word ptr [esp + 2], CODE3
        mov     word ptr [esp + 8], 0FF00h
        mov     word ptr [esp + 10], DATA3
        DB      66h, 0CAh, 4, 0
r3_retfw:
        mov     eax, esp
        cmp     eax, 0FF04h
        CHECK   e, 14
        BACK0   r0_retfw, 15
        IRET_TO STACK3_DOWN, 2000h, CODE3, r3_down   ; an expand-down outer stack
r3_down:
        push    12345678h
        pop     eax
        BACK0   r0_down, 16
        IRET_TO DATA3, STACK3_TOP, CONF0 + 3, r3_conforming   ; conforming code at ring 3
r3_conforming:
        mov     ax, cs
        cmp     ax, CONF0 + 3
        CHECK   e, 17
        BACK0   r0_conforming, 18
        IRET_TO DATA2, STACK2_TOP, CODE2, r2   ; ring 2, then INT to ring 1 (the TSS's level 1 stack)
r2:
        mov     ax, DATA3
        mov     ds, ax
        mov     dword ptr [resume0], OFFSET r0_from1
        int     22h
        FAIL    19
r0_from1:
        push    DATA1                           ; RETF to ring 1
        push    STACK1_TOP - 100h
        push    CODE1
        push    OFFSET r1_retf
        retf
r1_retf:
        BACK0   r0_retf1, 20

; ---- 21-29: the accessed bits clear (the long forms) ----
        FRESH   CODE3
        IRET_TO DATA3, STACK3_TOP, CODE3, r3_code_fresh
r3_code_fresh:
        BACK0   r0_code_fresh, 21
        FRESH   DATA3
        IRET_TO DATA3, STACK3_TOP, CODE3, r3_stack_fresh
r3_stack_fresh:
        BACK0   r0_stack_fresh, 22
        FRESH   CODE3
        FRESH   DATA3
        push    DATA3
        push    STACK3_TOP
        push    CODE3
        push    OFFSET r3_both_fresh
        retf
r3_both_fresh:
        mov     ax, DATA3                       ; INT through a handler whose descriptor is fresh (code's long
        mov     ds, ax                          ; form), then through a fresh SS0 (the stack's), then both
        int     24h
        mov     dword ptr [tss + 8], DATA0_B
        int     24h
        and     byte ptr [gdt2 + DATA0_B + 5], 0FEh
        and     byte ptr [gdt2 + CODE0_B + 5], 0FEh
        int     24h
        mov     dword ptr [tss + 8], DATA0
        BACK0   r0_fresh_inward, 23

; ---- 30-49: outward faults, at ring 0 ----
        mov     ax, DATA0
        mov     ds, ax
        IRET_FAULT 0, CODE3, 13, 0, 30          ; a null SS at RPL 0
        IRET_FAULT 3, CODE3, 13, 0, 31          ; ... at RPL 3
        IRET_FAULT DATA2, CODE3, 13, 68h, 32    ; SS's RPL not CS's
        IRET_FAULT DATA0 + 3, CODE3, 13, DATA0, 33   ; its DPL not the level
        IRET_FAULT STACK3_RO, CODE3, 13, STACK3_RO - 3, 34
        IRET_FAULT STACK3_16, CODE3, 13, STACK3_16 - 3, 35
        IRET_FAULT STACK3_NP, CODE3, 12, STACK3_NP - 3, 36
        IRET_FAULT 0F8h + 3, CODE3, 13, 0F8h, 37   ; outside the GDT
        IRET_FAULT CODE3, CODE3, 13, CODE3 - 3, 38   ; code
        IRET_FAULT 08h + 4 + 3, CODE3, 13, 0Ch, 39   ; TI set
        IRET_FAULT DATA3, CODE0 + 3, 13, CODE0, 40   ; CS's DPL not its RPL
        IRET_FAULT DATA3, CODE3_NP, 11, CODE3_NP - 3, 41
        IRET_FAULT DATA3, TSSSEL + 3, 13, TSSSEL, 42
        push    0                               ; RETF: a null outer SS
        push    STACK3_TOP
        push    CODE3
        push    OFFSET r3_never
        TRY     c43
        retf
        CATCH   c43, 13, 0, 43
        add     esp, 16
        mov     ax, STACK0LIM                   ; the outer SS read past the stack's limit: #SS(0)
        mov     ss, ax
        mov     esp, 80000h - 16                ; (EIP, CS, EFLAGS, ESP within; SS past)
        mov     dword ptr [esp], OFFSET r3_never
        mov     dword ptr [esp + 4], CODE3
        mov     dword ptr [esp + 8], USER_FLAGS
        mov     dword ptr [esp + 12], STACK3_TOP
        TRY     c44
        iretd
        CATCH   c44, 12, 0, 44
        mov     ax, DATA0
        mov     ss, ax
        mov     esp, STACK0_TOP

; ---- 50-59: inward events with an error code and without, from ring 3 ----
        IRET_TO DATA3, STACK3_TOP, CODE3, r3_events
r3_events:
        mov     ax, DATA3
        mov     ds, ax
        mov     ax, DATA0
        TRY     c50
        mov     ds, ax                          ; #GP(10h): a DPL 0 segment at CPL 3
        CATCH   c50, 13, DATA0, 50
        TRY     c51
        ud2
        CATCH   c51, 6, -1, 51
        TRY     c52
        int     20h
        CATCH   c52, 20h, -1, 52
        BACK0   r0_events, 53

; ---- 60-69: a GDT not 4-aligned: every descriptor long, both a ring change's ----
        mov     esi, OFFSET gdt2
        mov     edi, OFFSET gdt3
        mov     ecx, (gdt2_end - gdt2) / 4
        rep movsd
        lgdt    fword ptr [gdt3_pointer]
        IRET_TO DATA3, STACK3_TOP, CODE3, r3_misaligned
r3_misaligned:
        mov     ax, DATA3
        mov     ds, ax
        int     24h
        BACK0   r0_misaligned, 60
        lgdt    fword ptr [gdt2_pointer]

; ---- 70-89: in ring 3, the TSS's stack refused or taken (conforming handlers for #TS, #SS, #GP) ----
        SET_GATE 10, conforming10
        mov     word ptr [idt + 10 * 8 + 2], CONF0
        SET_GATE 12, conforming12
        mov     word ptr [idt + 12 * 8 + 2], CONF0
        SET_GATE 13, conforming13
        mov     word ptr [idt + 13 * 8 + 2], CONF0
        mov     ax, TSS_SHORT
        ltr     ax
        IRET_TO DATA3, STACK3_TOP, CODE3, r3_tail
r3_tail:
        mov     ax, DATA3
        mov     ds, ax
        mov     es, ax
        SS0_FAULT 0, 10, 0, 70                  ; (INT n: EXT clear)
        SS0_FAULT DATA2, 10, 68h, 71
        SS0_FAULT DATA3 - 3, 10, DATA3 - 3, 72  ; RPL 0, DPL 3
        SS0_FAULT RO0, 10, RO0, 73
        SS0_FAULT NP0, 12, NP0, 74
        SS0_FAULT 0F8h, 10, 0F8h, 75
        SS0_FAULT CODE0, 10, CODE0, 76
        mov     dword ptr [tss + 8], STACK0LIM  ; the room: past the limit, across 0, within
        mov     dword ptr [tss + 4], 80004h
        TRY     c77
        int     20h
        CATCH   c77, 12, STACK0LIM, 77
        mov     dword ptr [tss + 4], 10
        TRY     c78
        int     20h
        CATCH   c78, 12, STACK0LIM, 78
        mov     dword ptr [tss + 4], 80000h
        int     24h
        mov     dword ptr [tss + 8], DOWN0      ; an expand-down SS0: below its limit, then above
        mov     dword ptr [tss + 4], 1010h
        TRY     c79
        int     24h
        CATCH   c79, 12, DOWN0, 79
        mov     dword ptr [tss + 4], 1040h
        int     24h
        mov     dword ptr [tss + 8], DATA0
        mov     dword ptr [tss + 4], STACK0_TOP
        TRY     c80
        mov     ax, DATA0
        mov     fs, ax                          ; #GP(10h), to the conforming handler at ring 3
        CATCH   c80, 13, DATA0, 80
        TRY     c81
        int     22h                             ; level 1's field past TR's limit: #TS(TR)
        CATCH   c81, 10, TSS_SHORT, 81
        xor     eax, eax                        ; (the frames logged compared in memory)
        out     84h, eax
        jmp     $                               ; the end (HLT at ring 3 raises #GP)

r3_never:
        FAIL    99

; ---- handlers ----
; at ring 0 from an inner-level INT 21h: the frame logged, then on at `resume0` with the ring 0 segments
to_ring0:
        mov     esi, esp
        mov     edi, ss:[frame_at]
        mov     ax, DATA0
        mov     ds, ax
        mov     es, ax
        mov     fs, ax
        mov     gs, ax
        mov     ecx, 5
        rep movsd
        mov     [frame_at], edi
        mov     esp, STACK0_TOP
        jmp     dword ptr [resume0]
; at ring 1 from INT 22h at ring 2: the frame logged, CS and SS checked, then to ring 0
ring1_handler:
        mov     esi, esp
        mov     edi, ss:[frame_at]
        mov     ax, DATA1
        mov     es, ax
        mov     ds, ax
        mov     ecx, 5
        rep movsd
        mov     [frame_at], edi
        mov     ax, cs
        cmp     ax, CODE1
        CHECK   e, 90
        mov     ax, ss
        cmp     ax, DATA1
        CHECK   e, 91
        int     21h
; at ring 0 from INT 24h: the frame logged (read through SS: an expand-down stack's base too), and back
returning_handler:
        push    eax
        push    edi
        push    ds
        mov     ax, DATA0
        mov     ds, ax
        mov     edi, [frame_at]
        mov     eax, [esp + 12]
        mov     [edi], eax
        mov     eax, [esp + 16]
        mov     [edi + 4], eax
        mov     eax, [esp + 20]
        mov     [edi + 8], eax
        mov     eax, [esp + 24]
        mov     [edi + 12], eax
        mov     eax, [esp + 28]
        mov     [edi + 16], eax
        add     dword ptr [frame_at], 20
        pop     ds
        pop     edi
        pop     eax
        iretd
; at ring 3 (conforming), for #TS, #SS, #GP: the vector and the code, then on at `recover`
conforming10:
        push    10
        jmp     conforming_common
conforming12:
        push    12
        jmp     conforming_common
conforming13:
        push    13
        jmp     conforming_common
conforming_common:
        pop     dword ptr ss:[last_vector]
        pop     dword ptr ss:[last_code]
        add     esp, 12
        jmp     dword ptr ss:[recover]

        .DATA
        ALIGN   8
gdt2    DB      gdt_end - gdt DUP (0)           ; testlib's, copied
        DD      0000FFFFh, 00CF7200h            ; 88 ring 3 data, not present
        DD      0000FFFFh, 00CFF000h            ; 90 ring 3 data, read-only
        DD      0000FFFFh, 008FF200h            ; 98 ring 3 data, B clear
        DD      00000FFFh, 0040F630h            ; A0 ring 3 data, expand-down, base 300000h, limit FFF, B
        DD      0000FFFFh, 00CFDA00h            ; A8 ring 2 code
        DD      0000FFFFh, 00CFBA00h            ; B0 ring 1 code
        DD      0000FFFFh, 00CFB200h            ; B8 ring 1 data
        DD      0000FFFFh, 00CF7A00h            ; C0 ring 3 code, not present
        DD      0000FFFFh, 00CF9200h            ; C8 ring 0 data
        DD      0000FFFFh, 00CF9A00h            ; D0 ring 0 code
        DD      0000000Fh, 00008900h            ; D8 the TSS, limit 0Fh (base filled in)
gdt2_end:
gdt2_pointer DW gdt2_end - gdt2 - 1
        DD      gdt2
        ALIGN   4
        DW      0
gdt3    DB      gdt2_end - gdt2 DUP (0)         ; (2 above a multiple of 4)
gdt3_pointer DW gdt2_end - gdt2 - 1
        DD      gdt3
        ALIGN   4
resume0     DD  0
frame_at    DD  frames
frames      DD  64 DUP (0)
        .CODE
