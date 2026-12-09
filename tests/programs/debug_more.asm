; debug_more.asm: the debug cases debug.asm, int_soft.asm and the TF programs leave out (Intel's i486
; PRM ch. 11 and 9.8): INT3 at ring 3, data breakpoints on the less common accesses, two #DB causes in
; one trap, an instruction breakpoint on a prefixed instruction, and a debugger's software breakpoint
; end to end. The testbench also compares the CPU with the model at every instruction.
; 1-8    INT3 (CC) and INT 3 (CD 03) at ring 3: through gate 3 (DPL 3) to ring 0 and back, the frame's
;        EIP the next instruction's; gate 3 at DPL 0: both forms #GP(3 * 8 + 2) (INT n, INT3 and INTO
;        check the gate's DPL; an exception wouldn't)
; 10-14  REP MOVSB, a write breakpoint on the destination's byte 5: the trap after that element, its
;        return EIP the REP MOVSB's own with ECX = 2 elements left; then the copy finishes
; 15-16  a dword write crossing a dword boundary, a breakpoint on its second dword
; 17-19  a dword read crossing a cache line, a breakpoint on the next line's first byte; and on the
;        byte after the read: no trap
; 20-23  PUSH and CALL: write breakpoints on the slots they write; CALL's trap returns to its target
; 24-27  x87: FSTP m32 into a write breakpoint; FLD m64 (one 8-byte read) with a breakpoint on its
;        second dword
; 28-29  breakpoints match linear addresses: a write to FS:[10h], FS based at 100000h, hits the
;        breakpoint on 100010h and not the one on 10h
; 30-32  TF and a data breakpoint on the same instruction: one #DB, DR6 with BS and B0
; 33-37  an instruction breakpoint on a prefixed instruction: on its first prefix it faults there; on
;        the opcode byte after the prefix it never matches (PRM 11.2.2)
; 40-49  a debugger's software breakpoint: CC written over `victim`'s first byte; the INT3 handler puts
;        the byte back, backs EIP up one and sets TF; the #DB handler writes the CC back (still armed)
;        and clears TF. Two calls hit it; once removed, none
        INCLUDE "testlib.inc"

; DR7: L0 1, L1 4, L2 10h, L3 40h; LE and GE 300h (exact reporting); R/Wn and LENn at 16 + 4n:
; R/W 00 execute, 01 writes, 11 reads and writes; LEN 00 one byte, 01 two, 11 four
DR7_EXACT EQU   300h

tests:
; ---- 1-8: INT3 at ring 3 ----
        SET_GATE 57h, ring0_back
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
        TRY     c1
        int     3                               ; CC: gate 3 is DPL 3: to ring 0 and back
i3_next:
        CATCH   c1, 3, -1, 1
        cmp     dword ptr [last_eip], OFFSET i3_next
        CHECK   e, 2
        cmp     dword ptr [last_cs], CODE3
        CHECK   e, 3
        TRY     c4
        DB      0CDh, 03h                       ; INT 3, the two-byte form: the same here
i3_next2:
        CATCH   c4, 3, -1, 4
        cmp     dword ptr [last_eip], OFFSET i3_next2
        CHECK   e, 5
        mov     byte ptr [idt + 3 * 8 + 5], 8Eh ; gate 3: P, DPL 0, 32-bit interrupt gate
        TRY     c6
        int     3                               ; CPL 3 > DPL 0: #GP, the IDT entry's selector form
        CATCH   c6, 13, 3 * 8 + 2, 6
        TRY     c7
        DB      0CDh, 03h
        CATCH   c7, 13, 3 * 8 + 2, 7
        mov     byte ptr [idt + 3 * 8 + 5], 0EEh ; DPL 3 again
        int     57h                             ; back to ring 0
        FAIL    8

ring0_back:
        mov     esp, STACK0_TOP
        mov     ax, DATA0
        mov     ds, ax
        mov     es, ax
        mov     ss, ax
        SET_GATE 1, db_handler

; ---- 10-14: REP MOVSB with a write breakpoint on one element ----
        mov     dword ptr [db_log], 0
        mov     eax, OFFSET dst + 5
        mov     dr0, eax
        mov     eax, DR7_EXACT OR 1 OR 00010000h          ; L0, R/W0 writes, LEN0 one byte
        mov     dr7, eax
        mov     esi, OFFSET src
        mov     edi, OFFSET dst
        mov     ecx, 8
        cld
rep_site:
        rep movsb
        xor     eax, eax
        mov     dr7, eax
        cmp     dword ptr [db_log], 1
        CHECK   e, 10
        cmp     dword ptr [db_log + 4], OFFSET rep_site    ; the trap's EIP: the REP, not done
        CHECK   e, 11
        cmp     dword ptr [db_log + 12], 2                 ; ECX at the trap: elements 6 and 7 left
        CHECK   e, 12
        mov     eax, [db_log + 8]
        and     eax, 0Fh
        cmp     eax, 1                                     ; B0
        CHECK   e, 13
        mov     eax, [dst + 4]
        cmp     eax, [src + 4]                             ; and the copy finished
        CHECK   e, 14

; ---- 15-16: a dword write across a dword boundary ----
        mov     dword ptr [db_log], 0
        mov     eax, OFFSET pair + 4
        mov     dr1, eax
        mov     eax, DR7_EXACT OR 4 OR 00D00000h          ; L1, R/W1 writes, LEN1 four bytes
        mov     dr7, eax
        mov     dword ptr [pair + 2], 11223344h            ; bytes 2-5: its second half is watched
cross_next:
        xor     eax, eax
        mov     dr7, eax
        cmp     dword ptr [db_log], 1
        CHECK   e, 15
        cmp     dword ptr [db_log + 4], OFFSET cross_next
        CHECK   e, 16

; ---- 17-19: a dword read across a cache line ----
        mov     dword ptr [db_log], 0
        mov     eax, OFFSET lines + 16
        mov     dr2, eax
        mov     eax, DR7_EXACT OR 10h OR 03000000h        ; L2, R/W2 reads and writes, LEN2 one byte
        mov     dr7, eax
        mov     eax, dword ptr [lines + 14]                ; bytes 14-17: two in the next line
line_next:
        xor     eax, eax
        mov     dr7, eax
        cmp     dword ptr [db_log], 1
        CHECK   e, 17
        mov     eax, [db_log + 8]
        and     eax, 0Fh
        cmp     eax, 4                                     ; B2
        CHECK   e, 18
        mov     dword ptr [db_log], 0
        mov     eax, OFFSET lines + 18                     ; the byte after the read: no trap
        mov     dr2, eax
        mov     eax, DR7_EXACT OR 10h OR 03000000h
        mov     dr7, eax
        mov     eax, dword ptr [lines + 14]
        xor     eax, eax
        mov     dr7, eax
        cmp     dword ptr [db_log], 0
        CHECK   e, 19

; ---- 20-23: PUSH and CALL write the watched stack slot ----
        mov     dword ptr [db_log], 0
        lea     eax, [esp - 4]
        mov     dr0, eax
        mov     eax, DR7_EXACT OR 1 OR 000D0000h          ; L0, R/W0 writes, LEN0 four bytes
        mov     dr7, eax
        push    ecx
push_next:
        pop     ecx
        xor     eax, eax
        mov     dr7, eax
        cmp     dword ptr [db_log], 1
        CHECK   e, 20
        cmp     dword ptr [db_log + 4], OFFSET push_next
        CHECK   e, 21
        mov     dword ptr [db_log], 0
        mov     eax, DR7_EXACT OR 1 OR 000D0000h          ; (DR0 still the slot below ESP)
        mov     dr7, eax
        call    callee                                     ; the trap after the CALL: at its target
        xor     eax, eax
        mov     dr7, eax
        cmp     dword ptr [db_log], 1
        CHECK   e, 22
        cmp     dword ptr [db_log + 4], OFFSET callee
        CHECK   e, 23

; ---- 24-27: x87 accesses ----
        finit
        fld1
        mov     dword ptr [db_log], 0
        mov     eax, OFFSET fwatch
        mov     dr1, eax
        mov     eax, DR7_EXACT OR 4 OR 00D00000h          ; L1, R/W1 writes, LEN1 four bytes
        mov     dr7, eax
        fstp    dword ptr [fwatch]
fst_next:
        xor     eax, eax
        mov     dr7, eax
        cmp     dword ptr [db_log], 1
        CHECK   e, 24
        cmp     dword ptr [db_log + 4], OFFSET fst_next
        CHECK   e, 25
        mov     dword ptr [db_log], 0
        mov     eax, OFFSET fwatch8 + 4
        mov     dr3, eax
        mov     eax, DR7_EXACT OR 40h OR 0F0000000h       ; L3, R/W3 reads and writes, LEN3 four bytes
        mov     dr7, eax
        fld     qword ptr [fwatch8]                        ; one 8-byte read: its second dword watched
fld_next:
        xor     eax, eax
        mov     dr7, eax
        fstp    st(0)
        cmp     dword ptr [db_log], 1
        CHECK   e, 26
        mov     eax, [db_log + 8]
        and     eax, 0Fh
        cmp     eax, 8                                     ; B3
        CHECK   e, 27

; ---- 28-29: linear addresses ----
        mov     ax, SMALL0                                 ; base 100000h
        mov     fs, ax
        mov     dword ptr [db_log], 0
        mov     eax, 100010h
        mov     dr0, eax
        mov     eax, 10h
        mov     dr1, eax
        mov     eax, DR7_EXACT OR 5 OR 00DD0000h          ; L0, L1: both writes, four bytes
        mov     dr7, eax
        mov     dword ptr fs:[10h], 1                      ; linear 100010h
        xor     eax, eax
        mov     dr7, eax
        cmp     dword ptr [db_log], 1
        CHECK   e, 28
        mov     eax, [db_log + 8]
        and     eax, 0Fh
        cmp     eax, 1                                     ; B0 only
        CHECK   e, 29

; ---- 30-32: the single step and a data breakpoint in one trap ----
        mov     dword ptr [db_log], 0
        mov     eax, OFFSET watched
        mov     dr0, eax
        mov     eax, DR7_EXACT OR 1 OR 000D0000h
        mov     dr7, eax
        pushfd
        or      dword ptr [esp], 100h
        popfd                                              ; TF: the trap after the next instruction
        mov     dword ptr [watched], 7                     ; watched, and stepped: one #DB (its handler clears TF)
both_next:
        xor     eax, eax
        mov     dr7, eax
        cmp     dword ptr [db_log], 1
        CHECK   e, 30
        cmp     dword ptr [db_log + 4], OFFSET both_next
        CHECK   e, 31
        mov     eax, [db_log + 8]
        and     eax, 400Fh
        cmp     eax, 4001h                                 ; BS and B0
        CHECK   e, 32

; ---- 33-37: an instruction breakpoint on a prefixed instruction ----
        mov     dword ptr [db_log], 0
        mov     eax, OFFSET pfx_site
        mov     dr0, eax
        mov     eax, DR7_EXACT OR 1                        ; L0, execute, one byte
        mov     dr7, eax
        xor     ecx, ecx
pfx_site:
        inc     cx                                         ; 66h 41h: the breakpoint on the prefix
        xor     eax, eax
        mov     dr7, eax
        cmp     dword ptr [db_log], 1
        CHECK   e, 33
        cmp     dword ptr [db_log + 4], OFFSET pfx_site    ; a fault: before the instruction
        CHECK   e, 34
        cmp     ecx, 1                                     ; then it ran once (RF)
        CHECK   e, 35
        mov     dword ptr [db_log], 0
        mov     eax, OFFSET pfx_site2 + 1                  ; the opcode byte after the prefix
        mov     dr0, eax
        mov     eax, DR7_EXACT OR 1
        mov     dr7, eax
pfx_site2:
        inc     cx
        xor     eax, eax
        mov     dr7, eax
        cmp     dword ptr [db_log], 0                      ; never an instruction's first byte
        CHECK   e, 36
        cmp     ecx, 2
        CHECK   e, 37

; ---- 40-49: a debugger's software breakpoint ----
        SET_GATE 3, sw_breakpoint
        SET_GATE 1, sw_step
        mov     al, byte ptr [victim]
        mov     byte ptr [saved_byte], al
        mov     byte ptr [victim], 0CCh                    ; armed
        mov     eax, 5
        call    victim
        cmp     eax, 1006h                                 ; the restored instruction ran
        CHECK   e, 40
        cmp     dword ptr [bp_hits], 1
        CHECK   e, 41
        cmp     dword ptr [bp_eip], OFFSET victim
        CHECK   e, 42
        cmp     dword ptr [step_hits], 1
        CHECK   e, 43
        cmp     dword ptr [step_eip], OFFSET victim_second ; the step: after the restored instruction
        CHECK   e, 44
        cmp     byte ptr [victim], 0CCh                    ; armed again
        CHECK   e, 45
        mov     eax, 5
        call    victim                                     ; hit again
        cmp     eax, 1006h
        CHECK   e, 46
        cmp     dword ptr [bp_hits], 2
        CHECK   e, 47
        mov     al, byte ptr [saved_byte]
        mov     byte ptr [victim], al                      ; removed
        mov     eax, 5
        call    victim
        cmp     eax, 1006h
        CHECK   e, 48
        cmp     dword ptr [bp_hits], 2                     ; no hit
        CHECK   e, 49
        PASS

callee:
        ret

; the debugged routine: its first instruction gets the CC
victim:
        add     eax, 1000h
victim_second:
        inc     eax
        ret

; the #DB handler: count, the return EIP, DR6, ECX; then DR6 cleared and TF cleared in the frame
db_handler:
        push    eax
        inc     dword ptr ss:[db_log]
        mov     eax, [esp + 4]
        mov     ss:[db_log + 4], eax
        mov     eax, dr6
        mov     ss:[db_log + 8], eax
        mov     ss:[db_log + 12], ecx
        xor     eax, eax
        mov     dr6, eax
        and     dword ptr [esp + 12], NOT 100h
        pop     eax
        iret

; the debugger's INT3 handler: the original byte back, EIP back to it, TF to step it
sw_breakpoint:
        push    eax
        inc     dword ptr ss:[bp_hits]
        mov     eax, [esp + 4]
        dec     eax                                        ; the CC's address
        mov     [esp + 4], eax
        mov     ss:[bp_eip], eax
        mov     al, ss:[saved_byte]
        mov     byte ptr ds:[victim], al
        or      dword ptr [esp + 12], 100h
        pop     eax
        iret

; its #DB handler (the single step): the CC back, TF cleared, DR6 cleared
sw_step:
        push    eax
        inc     dword ptr ss:[step_hits]
        mov     eax, [esp + 4]
        mov     ss:[step_eip], eax
        mov     byte ptr ds:[victim], 0CCh
        and     dword ptr [esp + 12], NOT 100h
        xor     eax, eax
        mov     dr6, eax
        pop     eax
        iret

        .DATA
        ALIGN   16
lines   DB      32 DUP (0)                      ; two cache lines
src     DB      1, 2, 3, 4, 5, 6, 7, 8
dst     DB      8 DUP (0)
pair    DD      0, 0
watched DD      0
fwatch  DD      0
        ALIGN   8
fwatch8 DD      0, 3FF80000h                    ; 1.5
db_log  DD      0, 0, 0, 0                      ; the #DB handler's record: count, last EIP, DR6, ECX
bp_hits DD      0
bp_eip  DD      0
step_hits DD    0
step_eip DD     0
saved_byte DB   0
        .CODE
