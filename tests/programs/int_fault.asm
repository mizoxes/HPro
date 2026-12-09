; int_fault.asm: faults while delivering an interrupt, and the outer IRET (step 3, stage C2), checked against
; the i486's rules (PRM 9.5-9.9; protection.md §3). Each check has a number, reported if it fails.
; 1-3   INTERRUPT's checks at the same level: a not-present gate, a gate of another type (a task gate),
; the gate's code segment not present;
; 4     #DF: #GP while delivering #NP (the #NP gate's selector null);
; 5-6   at a ring change from ring 3: a bad SS0 (read-only data: #TS(SS0)) and a frame past SS0's limit
; (#SS(SS0)), each delivered at ring 3 through a conforming code segment (no stack switch), whose
; handler mends the TSS and returns to the INT, which then succeeds;
; 7     the outer IRET: from a ring 0 handler back to ring 3, FS (a DPL 0 segment) is nulled, GS (DPL 3)
; kept;
; 9     EXT in the code of a fault raised during an exception's delivery (#UD through a not-present
; gate: #NP with EXT);
; 8     shutdown: #NP, then #GP while delivering it, then a not-present #DF gate. The program says so
; first (OUT 86h, EAX = 5Dh: the end is a shutdown), and the runner takes the shutdown as its end.
        INCLUDE "testlib.inc"

EXPECT_SHUTDOWN EQU 5Dh

tests:
; ---- 1-3: INTERRUPT's checks ----
        and     byte ptr [idt + 60h * 8 + 5], 7Fh ; gate 60h not present
        TRY     c1
        int     60h
        CATCH   c1, 11, 60h*8+2, 1              ; #NP(IDT index, IDT bit)
        mov     byte ptr [idt + 61h * 8 + 5], 0E5h ; gate 61h: present, DPL 3, a task gate (type 5)
        TRY     c2
        int     61h
        CATCH   c2, 13, 61h*8+2, 2              ; #GP(IDT index, IDT bit)
        mov     dword ptr [gdt + CODE16 + 4], 00CF1A00h ; CODE16's slot: a 32-bit code segment, not present
        mov     word ptr [idt + 62h * 8 + 2], CODE16 ; gate 62h's handler in it
        TRY     c3
        int     62h
        CATCH   c3, 11, CODE16, 3               ; #NP(the selector)

; ---- 9: EXT (HSoC D80): a fault raised while an exception is delivered has EXT = 1 in its code. #UD
; through a not-present gate: #UD is benign, so the #NP is delivered, its code the gate's with EXT ----
        and     byte ptr [idt + 6 * 8 + 5], 7Fh ; the #UD gate not present
        TRY     c9
        ud2
        CATCH   c9, 11, 6*8+2+1, 9              ; #NP(IDT index, IDT bit, EXT)
        or      byte ptr [idt + 6 * 8 + 5], 80h

; ---- 4: #DF ----
        mov     word ptr [idt + 11 * 8 + 2], 0  ; the #NP gate's selector null
        mov     ax, NP0
        TRY     c4
        mov     fs, ax                          ; #NP(NP0); delivering it: #GP; contributory twice: #DF
        CATCH   c4, 8, 0, 4
        mov     word ptr [idt + 11 * 8 + 2], CODE0

; ---- 5-7: ring 3 ----
        SET_GATE 10, conf_ts                    ; #TS and #SS: conforming, delivered at ring 3
        mov     word ptr [idt + 10 * 8 + 2], CONF0
        SET_GATE 12, conf_ss
        mov     word ptr [idt + 12 * 8 + 2], CONF0
        SET_GATE 57h, ring0_outer               ; 7: a ring 0 handler that returns by IRET
        SET_GATE 58h, ring0_last                ; the way back to ring 0
        push    DATA3
        push    STACK3_TOP
        pushfd
        push    CODE3
        push    OFFSET ring3
        iretd
ring3:
        mov     ax, DATA3
        mov     ds, ax
        mov     es, ax
; 5: a bad SS0
        mov     dword ptr [conf_vector], 0
        mov     dword ptr [tss + 8], RO0
        TRY     c5
        int     56h                             ; #TS(RO0) at the switch; mended; the INT again: ring 0
        CATCH   c5, 56h, -1, 50
        cmp     dword ptr [conf_vector], 10
        CHECK   e, 51
        cmp     dword ptr [conf_code], RO0
        CHECK   e, 52
; 6: a frame past SS0's limit (STACK0LIM, limit 7FFFFh; ESP0 10h: the 20 bytes wrap below 0)
        mov     dword ptr [conf_vector], 0
        mov     dword ptr [tss + 8], STACK0LIM
        mov     dword ptr [tss + 4], 10h
        TRY     c6
        int     56h
        CATCH   c6, 56h, -1, 60
        cmp     dword ptr [conf_vector], 12
        CHECK   e, 61
        cmp     dword ptr [conf_code], STACK0LIM
        CHECK   e, 62
; 7: the outer IRET
        int     57h                             ; ring0_outer loads FS = DATA0, GS = DATA3, and IRETs
        mov     ax, fs
        cmp     ax, 0                           ; DPL 0 < CPL 3: nulled
        CHECK   e, 70
        mov     ax, gs
        cmp     ax, DATA3                       ; DPL 3: kept
        CHECK   e, 71
        mov     ax, cs
        and     ax, 3
        cmp     ax, 3
        CHECK   e, 72
        int     58h                             ; to ring0_last, at ring 0

ring0_outer:                                    ; (at ring 0, on the TSS's stack: the INT's frame)
        mov     ax, DATA0
        mov     fs, ax
        mov     ax, DATA3
        mov     gs, ax
        iretd

ring0_last:
        mov     ax, DATA0
        mov     ds, ax
        mov     es, ax
; ---- 8: shutdown ----
        mov     word ptr [idt + 11 * 8 + 2], 0  ; the #NP gate's selector null again
        and     byte ptr [idt + 8 * 8 + 5], 7Fh ; and the #DF gate not present
        mov     eax, EXPECT_SHUTDOWN
        out     86h, eax
        mov     ax, NP0
        mov     fs, ax                          ; #NP; #GP delivering it: #DF; #NP delivering #DF: shutdown
        FAIL    80                              ; (not reached)

; the conforming handlers (CPL 3, the interrupted stack): record, mend the TSS, return to the INT
conf_ts:
        push    eax
        mov     dword ptr ss:[conf_vector], 10
        jmp     conf_common
conf_ss:
        push    eax
        mov     dword ptr ss:[conf_vector], 12
conf_common:
        mov     eax, [esp + 4]                  ; the error code
        mov     ss:[conf_code], eax
        mov     dword ptr ss:[tss + 8], DATA0   ; SS0 and ESP0 as testlib.inc set them
        mov     dword ptr ss:[tss + 4], STACK0_TOP
        pop     eax
        add     esp, 4                          ; the error code
        iretd

        .DATA
conf_vector DD      0
conf_code   DD      0
        .CODE
