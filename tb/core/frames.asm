; tb/core/frames.asm: M6c4's frames at a stack's limit, checked against the model at every retirement (`make
; core_system`, 8 buses), through HSoC's testlib. On a ring 3 stack whose limit is a page (SMALL3), a frame
; that doesn't fit raises #SS(0) and writes none of itself, ESP kept (the model's: not D84's), whether its
; bottom wraps past the limit (1-13: ESP 6, one dword fits below it) or its top is past the limit (20-29: ESP
; just above it, the bottom fitting): INT n through a conforming handler (the same level), #UD's delivery the
; same way, a far CALL, ENTER with a level; while PUSHAD's pushes before its faulting one stay written (D84).
; ENTER's frame fitting but a copy's read past the limit writes nothing either. Ring 3's deliveries to ring 3
; handlers (conforming, and CODE3's) also take the predicted inward form's assist back to the short form. The stack's bytes where a
; frame would go start marked, and each is checked unwritten. Each #SS is delivered at ring 0.
    INCLUDE "testlib.inc"

SMALL3  EQU     88h + 3                 ; ring 3 data, base 60000h, limit 0FFFh, B
MARK    EQU     0A5A5A5A5h

; to ring 3 by IRETD
IRET_TO MACRO   ss_sel, esp_value, cs_sel, target
        push    ss_sel
        push    esp_value
        push    0002h
        push    cs_sel
        push    OFFSET target
        iretd
        ENDM

tests:
        mov     esi, OFFSET gdt
        mov     edi, OFFSET gdt2
        mov     ecx, (gdt_end - gdt) / 4
        rep movsd
        lgdt    fword ptr [gdt2_pointer]
        SET_GATE 21h, to_ring0
        SET_GATE 24h, conforming_return         ; INT 24h and #UD: at ring 3 (conforming), no stack switch
        mov     word ptr [idt + 24h * 8 + 2], CONF0
        SET_GATE 6, conforming_return
        mov     word ptr [idt + 6 * 8 + 2], CONF0
        SET_GATE 25h, conforming_return         ; INT 25h: CODE3's
        mov     word ptr [idt + 25h * 8 + 2], CODE3
        mov     edi, 60000h                     ; the stack's first 16 bytes marked, and its last 16 and the 16 past it
        mov     eax, MARK
        mov     ecx, 4
        rep stosd
        mov     edi, 60FF0h
        mov     ecx, 8
        rep stosd
        mov     edi, 60070h
        mov     ecx, 4
        rep stosd
        IRET_TO SMALL3, 6, CODE3, ring3

ring3:
        mov     ax, DATA3
        mov     ds, ax
        mov     es, ax
        TRY     c1
        int     24h                             ; EFLAGS at 2, CS past the limit
        CATCH   c1, 12, 0, 1
        cmp     esp, 6
        CHECK   e, 2
        cmp     dword ptr [60002h], MARK        ; (EFLAGS's dword not written)
        CHECK   e, 14
        TRY     c3
        ud2                                     ; #UD's frame the same
        CATCH   c3, 12, -1, 3
        cmp     esp, 6
        CHECK   e, 4
        cmp     dword ptr [60002h], MARK
        CHECK   e, 15
        TRY     c5
        DB      9Ah                             ; CALL FAR CODE3:never: CS at 2, EIP past the limit
        DD      OFFSET never
        DW      CODE3
        CATCH   c5, 12, 0, 5
        cmp     esp, 6
        CHECK   e, 6
        cmp     dword ptr [60002h], MARK
        CHECK   e, 16
        mov     ebp, 100h
        TRY     c7
        enter   8, 2                            ; EBP at 2, the level's copy past the limit
        CATCH   c7, 12, 0, 7
        cmp     esp, 6
        CHECK   e, 8
        cmp     ebp, 100h
        CHECK   e, 9
        cmp     dword ptr [60002h], MARK
        CHECK   e, 17
        mov     esp, 0Eh                        ; PUSHAD: EAX, ECX, EDX written, EBX past the limit
        mov     eax, 11111111h
        mov     ecx, 22222222h
        mov     edx, 33333333h
        TRY     c10
        pushad
        CATCH   c10, 12, 0, 10
        cmp     esp, 0Eh
        CHECK   e, 11
        cmp     dword ptr [6000Ah], 11111111h   ; (EAX's push written: D84)
        CHECK   e, 18
        mov     esp, 1006h                      ; 20-29: the top past the limit, the bottom fitting
        TRY     c20
        int     24h                             ; EIP at FFAh fits, CS and EFLAGS don't
        CATCH   c20, 12, 0, 20
        cmp     esp, 1006h
        CHECK   e, 21
        cmp     dword ptr [60FFAh], MARK        ; (EIP's dword not written)
        CHECK   e, 29
        TRY     c22
        ud2
        CATCH   c22, 12, -1, 22
        mov     esp, 1004h
        TRY     c23
        DB      9Ah                             ; CALL FAR: EIP at FFCh fits, CS doesn't
        DD      OFFSET never
        DW      CODE3
        CATCH   c23, 12, 0, 23
        cmp     esp, 1004h
        CHECK   e, 24
        cmp     dword ptr [60FFCh], MARK        ; (EIP's dword not written)
        CHECK   e, 30
        mov     ebp, 100h
        TRY     c25
        enter   8, 2                            ; EBP past the limit first
        CATCH   c25, 12, 0, 25
        cmp     ebp, 100h
        CHECK   e, 26
        mov     esp, 1008h
        TRY     c27
        pushad                                  ; EAX past the limit, ECX across it: none written
        CATCH   c27, 12, 0, 27
        cmp     esp, 1008h
        CHECK   e, 28
        mov     esp, 80h                        ; 31-33: ENTER's frame fits, its second copy's read doesn't
        mov     ebp, 6
        TRY     c31
        enter   8, 3
        CATCH   c31, 12, 0, 31
        cmp     ebp, 6
        CHECK   e, 32
        cmp     dword ptr [6007Ch], MARK        ; (EBP's push not written)
        CHECK   e, 33
        mov     esp, 100h                       ; frames that fit
        int     24h
        cmp     esp, 100h
        CHECK   e, 12
        int     25h                             ; (a ring 3 handler not conforming: the level kept too)
        cmp     esp, 100h
        CHECK   e, 19
        mov     dword ptr [resume0], OFFSET done
        int     21h
never:
        FAIL    13

done:
        PASS

; at ring 3 (conforming, or CODE3's) from INT 24h or 25h: back
conforming_return:
        iretd
; at ring 0 from an inner-level INT 21h: on at `resume0` with the ring 0 segments
to_ring0:
        mov     ax, DATA0
        mov     ds, ax
        mov     es, ax
        mov     esp, STACK0_TOP
        jmp     dword ptr [resume0]

        .DATA
        ALIGN   8
gdt2    DB      gdt_end - gdt DUP (0)           ; testlib's, copied
        DD      00000FFFh, 0040F206h            ; 88 ring 3 data, base 60000h, limit 0FFFh, B
gdt2_end:
gdt2_pointer DW gdt2_end - gdt2 - 1
        DD      gdt2
        ALIGN   4
resume0 DD      0
        .CODE
