; debug.asm: the debug and test registers (spec §2, HSoC D66; Intel's i486 PRM ch. 11), on the model until
; stage F's RTL: an instruction breakpoint (a fault before the instruction, RF in its frame lets the
; IRET run it), a data write breakpoint (a trap after the write, its return EIP the next instruction's),
; a data read/write breakpoint over a range hit by a neighbouring byte, a disabled one that still sets
; its B bit, GD (a #DB fault on a debug register access, BD set, GD cleared), DR4/DR5 as DR6/DR7, and
; TR3-TR7 as storage.
        INCLUDE "testlib.inc"


tests:
        SET_GATE 1, db_handler

; 1: an instruction breakpoint on `bp_target`: one #DB before it, then it runs (RF)
        mov     eax, OFFSET bp_target
        mov     dr0, eax
        mov     eax, 00000001h                  ; L0, R/W0 = 00 (execute), LEN0 = 00
        mov     dr7, eax
        xor     ecx, ecx
bp_target:
        inc     ecx                             ; breakpointed: runs once, after the handler
        xor     eax, eax
        mov     dr7, eax
        cmp     ecx, 1
        CHECK   e, 1
        cmp     dword ptr [db_log], 1
        CHECK   e, 2
        cmp     dword ptr [db_log + 4], OFFSET bp_target
        CHECK   e, 3
        mov     eax, [db_log + 8]
        and     eax, 0Fh
        cmp     eax, 1                          ; B0
        CHECK   e, 4

; 2: a data write breakpoint on a dword: the trap after the write, at the next instruction
        mov     dword ptr [db_log], 0
        mov     eax, OFFSET watched
        mov     dr1, eax
        mov     eax, 00D00004h                  ; L1, R/W1 = 01 (writes), LEN1 = 11 (4 bytes)
        mov     dr7, eax
        mov     dword ptr [watched], 5          ; a read of it would not trap
after_write:
        mov     eax, [watched]
        xor     eax, eax
        mov     dr7, eax
        cmp     dword ptr [db_log], 1
        CHECK   e, 5
        cmp     dword ptr [db_log + 4], OFFSET after_write
        CHECK   e, 6
        mov     eax, [db_log + 8]
        and     eax, 0Fh
        cmp     eax, 2                          ; B1
        CHECK   e, 7

; 3: a read/write breakpoint on a 2-byte range, hit by a byte read of its second byte; DR2, disabled,
; matching the same access, sets B2 too
        mov     dword ptr [db_log], 0
        mov     eax, OFFSET watched
        mov     dr3, eax
        mov     dr2, eax
        mov     eax, 7F000040h                  ; L3, R/W3 = 11, LEN3 = 01; R/W2 = 11, LEN2 = 11 (not enabled)
        mov     dr7, eax
        mov     al, [watched + 1]
        xor     eax, eax
        mov     dr7, eax
        cmp     dword ptr [db_log], 1
        CHECK   e, 8
        mov     eax, [db_log + 8]
        and     eax, 0Fh
        cmp     eax, 0Ch                        ; B3, and B2 though not enabled
        CHECK   e, 9

; 4: GD: the next debug register access is a #DB fault with BD set and GD cleared
        mov     dword ptr [db_log], 0
        xor     eax, eax
        mov     dr6, eax
        mov     eax, 00002000h                  ; GD
        mov     dr7, eax
gd_access:
        mov     eax, dr0                        ; faults once; after the handler GD is clear and it runs
        cmp     dword ptr [db_log], 1
        CHECK   e, 10
        cmp     dword ptr [db_log + 4], OFFSET gd_access
        CHECK   e, 11
        test    dword ptr [db_log + 8], 2000h   ; BD
        CHECK   nz, 12
        mov     eax, dr7
        test    eax, 2000h
        CHECK   z, 13

; 5: DR4 and DR5 are DR6 and DR7; TR3-TR7 hold what is written
        mov     eax, 0000000Fh
        mov     dr6, eax
        mov     eax, dr4
        cmp     eax, 0000000Fh
        CHECK   e, 14
        mov     eax, 12345678h
        mov     tr3, eax
        mov     eax, 9ABCDEF0h
        mov     tr7, eax
        mov     eax, tr3
        cmp     eax, 12345678h
        CHECK   e, 15
        mov     eax, tr7
        cmp     eax, 9ABCDEF0h
        CHECK   e, 16
        PASS

; the #DB handler: count, the return EIP, DR6 (then DR6's B bits cleared, as a handler should)
db_handler:
        push    eax
        inc     dword ptr ss:[db_log]
        mov     eax, [esp + 4]
        mov     ss:[db_log + 4], eax
        mov     eax, dr6
        mov     ss:[db_log + 8], eax
        xor     eax, eax
        mov     dr6, eax
        pop     eax
        iret

        .DATA
watched:
        DD      0
db_log:                                         ; the #DB handler's record: count, last EIP, DR6
        DD      0, 0, 0
        .CODE
