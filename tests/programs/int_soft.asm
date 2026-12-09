; int_soft.asm: software events at ring 0 (bring-up step 3, stage C1): INT n,
; INT3 and INTO through testlib.inc's interrupt gates (the handler records the
; vector and resumes at the armed label by IRET), INTO not taken, a 66h INT n
; (its frame still 32-bit through a 32-bit gate: the handler reads the
; vector, the code slot and EIP at 32-bit offsets), and a trap gate (IF kept)
; against an interrupt gate (IF cleared).
        INCLUDE "testlib.inc"

tests:
        TRY     catch_1
        int     41h
        CATCH   catch_1, 41h, -1, 1

        TRY     catch_2
        int3
        CATCH   catch_2, 3, -1, 2

        mov     al, 7Fh
        add     al, 1                           ; OF = 1
        TRY     catch_3
        into
        CATCH   catch_3, 4, -1, 3

        mov     eax, [events]
        xor     ecx, ecx                        ; OF = 0: INTO raises nothing
        into
        cmp     eax, [events]
        CHECK   e, 4

        TRY     catch_4
        DB      66h
        int     42h
        CATCH   catch_4, 42h, -1, 5

; an interrupt gate clears IF, a trap gate keeps it (IF set first: CPL 0)
        SET_GATE 50h, if_probe
        SET_GATE 51h, if_probe
        or      byte ptr [idt + 51h * 8 + 5], 1 ; 0x51: a trap gate (type 15)
        sti
        int     50h
        cmp     dword ptr [if_seen], 0
        CHECK   e, 6
        int     51h
        cmp     dword ptr [if_seen], 200h
        CHECK   e, 7
        cli
        PASS

if_probe:
        push    eax
        pushfd
        pop     eax
        and     eax, 200h
        mov     ss:[if_seen], eax
        pop     eax
        iret

        .DATA
if_seen:
        DD      0FFFFFFFFh
        .CODE
