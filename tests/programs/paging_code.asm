; paging_code.asm: paging on the fetch side (stage E; ~/HSoC/docs/notes/paging.md, the code TLB): code fetched
; through linear pages mapped to other frames, against the i486's rules and the model.
; Identity mapping of the first 16 MB, user and writable, A and D clear; then:
;   700000h, 702000h-706000h  -> frame 600000h (routine A: EAX = 0A1h)
;   701000h                   -> frame 600000h too (an alias, for self-modifying code through it)
;   7FD000h                   -> frame 630000h; 7FE000h -> frame 631000h (present, never executed)
;   7FF000h                   -> frame 610000h; 800000h -> frame 620000h (an instruction across them)
;   400000h not present; 402000h supervisor
; The checks:
;   1-2   a call through an alias; the code walk sets the PTE's A
;   3-4   INVLPG, then the page remapped: the new frame's code runs
;   5     a CR3 write, the page mapped back: the old frame's code runs
;   6-7   a store through the alias right before the call (and with instructions between): the new code
;   8-13  a fetch #PF inside an instruction that runs into a not-present page (CR2 the page's first byte,
;         EIP the instruction's first byte; also with a prefix in the present page)
;   14-15 at CPL 3, a fetch from a supervisor page: #PF code 5, CR2 the target
;   16    six code pages in turn, twice (the four entries replaced, refilled from the main TLB)
;   17-18 a call to an instruction across two pages mapped to separate frames, twice (the second time
;         port T's pair takes the second line through the next page's entry)
;   19    a page only prefetched (behind a jump at a page's end) keeps its PTE's A clear
;   20-23 a code breakpoint on an instruction that runs into a not-present page: #DB first (a fault before
;         the instruction, PRM 11.3.1.1), then, after the handler's IRET with RF, the instruction's #PF
;   24-25 single-stepping onto a store that crosses into the next page (its first part waits in WB for the
;         next page's check, and the trap of the instruction before converts it)
        INCLUDE "testlib.inc"

PD EQU 300000h
PT EQU 301000h
ROUTINE_A  EQU 600000h
ROUTINE_B  EQU 601000h
FRAME_F    EQU 610000h
FRAME_G    EQU 620000h
FRAME_END  EQU 630000h
FRAME_NEXT EQU 631000h

; PTE for linear page `page` (its number) -> `frame`, user and writable
MAP MACRO page, frame
        mov     dword ptr [PT + page * 4], frame + 7h
        ENDM

tests:
; ---- the tables: identity, then the aliases ----
        mov     edi, PD
        mov     ecx, 1024
        xor     eax, eax
        rep     stosd
        mov     dword ptr [PD + 0], PT + 7h
        mov     dword ptr [PD + 4], PT + 1000h + 7h
        mov     dword ptr [PD + 8], PT + 2000h + 7h
        mov     dword ptr [PD + 12], PT + 3000h + 7h
        mov     edi, PT
        mov     eax, 7h
        mov     ecx, 4096
@@:     stosd
        add     eax, 1000h
        loop    @B
        mov     dword ptr [PT + 400h * 4], 400006h ; not present
        mov     dword ptr [PT + 402h * 4], 402003h ; supervisor
        MAP     700h, ROUTINE_A
        MAP     701h, ROUTINE_A
        MAP     702h, ROUTINE_A
        MAP     703h, ROUTINE_A
        MAP     704h, ROUTINE_A
        MAP     705h, ROUTINE_A
        MAP     706h, ROUTINE_A
        MAP     7FDh, FRAME_END
        MAP     7FEh, FRAME_NEXT
        MAP     7FFh, FRAME_F
        MAP     800h, FRAME_G
; ---- the code, written through the identity map ----
        mov     dword ptr [ROUTINE_A], 0A1B8h      ; mov eax, 0A1h
        mov     dword ptr [ROUTINE_A + 4], 0C300h  ; ... ret
        mov     dword ptr [ROUTINE_B], 0B2B8h      ; mov eax, 0B2h
        mov     dword ptr [ROUTINE_B + 4], 0C300h
        mov     dword ptr [FRAME_F + 0FFCh], 223344B8h ; at 7FFFFCh: mov eax, 11223344h (its last byte at 800000h)
        mov     word ptr [FRAME_G], 0C311h         ; ... ret at 800001h
        mov     byte ptr [3FFFFFh], 0B0h           ; at 3FFFFFh: mov al, imm8 (the imm8 in the not-present page)
        mov     eax, PD
        mov     cr3, eax
        mov     eax, cr0
        or      eax, 80000000h
        mov     cr0, eax

; ---- 1-2: a call through an alias; the code walk's A ----
        mov     eax, 700000h
        call    eax
        cmp     eax, 0A1h
        CHECK   e, 1
        test    dword ptr [PT + 700h * 4], 20h
        CHECK   nz, 2

; ---- 3-4: INVLPG, then the page remapped ----
        MAP     700h, ROUTINE_B
        invlpg  [700000h]
        call    near_700000
        cmp     eax, 0B2h
        CHECK   e, 3
        mov     eax, 700000h
        call    eax
        cmp     eax, 0B2h
        CHECK   e, 4

; ---- 5: a CR3 write, the page mapped back ----
        MAP     700h, ROUTINE_A
        mov     eax, PD
        mov     cr3, eax
        mov     eax, 700000h
        call    eax
        cmp     eax, 0A1h
        CHECK   e, 5

; ---- 6-7: self-modifying code through the alias at 701000h ----
        mov     byte ptr [701001h], 0C6h           ; mov eax, 0C6h (the byte the routine loads), written through the alias ...
        call    near_700000                        ; ... and called right behind the store
        cmp     eax, 0C6h
        CHECK   e, 6
        mov     byte ptr [701001h], 0D7h
        nop
        nop
        nop
        call    near_700000
        cmp     eax, 0D7h
        CHECK   e, 7
        mov     byte ptr [701001h], 0A1h           ; (routine A again)

; ---- 8-13: a fetch #PF inside an instruction ----
        TRY     c8
        mov     eax, 3FFFFFh
        jmp     eax                                ; mov al, imm8 with the imm8 at 400000h
        CATCH   c8, 14, 0, 8
        cmp     dword ptr [last_cr2], 400000h
        CHECK   e, 9
        cmp     dword ptr [last_eip], 3FFFFFh
        CHECK   e, 10
        mov     dword ptr [3FFFFCh], 0B8669090h    ; 3FFFFEh: 66h, 3FFFFFh: B8, the imm16 in the not-present page
        TRY     c11
        mov     eax, 3FFFFEh
        jmp     eax
        CATCH   c11, 14, 0, 11
        cmp     dword ptr [last_cr2], 400000h
        CHECK   e, 12
        cmp     dword ptr [last_eip], 3FFFFEh
        CHECK   e, 13

; ---- 14-15: at CPL 3, a fetch from a supervisor page ----
        SET_GATE 58h, back_in_ring0
        push    DATA3
        push    STACK3_TOP
        pushfd
        push    CODE3
        push    OFFSET in_ring3
        iretd
in_ring3:
        mov     ax, DATA3
        mov     ds, ax
        mov     es, ax
        mov     eax, 700000h                       ; a user page through an alias: runs
        call    eax
        cmp     eax, 0A1h
        CHECK   e, 14
        TRY     c15
        mov     eax, 402000h
        jmp     eax                                ; a supervisor page: #PF, code 5 (user, read, present)
        CATCH   c15, 14, 5, 15
        int     58h
        FAIL    16
back_in_ring0:
        mov     esp, STACK0_TOP
        mov     ax, DATA0
        mov     ds, ax
        mov     es, ax
        mov     ss, ax
        cmp     dword ptr [last_cr2], 402000h
        CHECK   e, 15

; ---- 16: six code pages in turn, twice ----
        xor     ebx, ebx
        mov     esi, 2
round:
        mov     edi, 700000h
@@:     mov     eax, edi
        call    eax
        add     ebx, eax
        add     edi, 1000h
        cmp     edi, 707000h
        jne     @B
        dec     esi
        jnz     round
        cmp     ebx, 0A1h * 14                     ; (seven pages, 701000h the alias among them, twice)
        CHECK   e, 16

; ---- 17-18: an instruction across two pages mapped to separate frames ----
        call    near_7FFFFC
        cmp     eax, 11223344h
        CHECK   e, 17
        xor     eax, eax
        call    near_7FFFFC
        cmp     eax, 11223344h
        CHECK   e, 18

; ---- 19: a page only prefetched keeps A clear ----
        mov     ecx, 3
        mov     eax, 7FDFF8h
        mov     edx, OFFSET prefetch_done
        ; 7FDFF8h: nop, nop, nop, loop 7FDFF8h (E2 FB), nop, jmp edx (FF E2): its last byte is the page's
        mov     dword ptr [FRAME_END + 0FF8h], 0E2909090h
        mov     dword ptr [FRAME_END + 0FFCh], 0E2FF90FBh
        jmp     eax
prefetch_done:
        test    dword ptr [PT + 7FEh * 4], 20h
        CHECK   z, 19

; ---- 20-23: a code breakpoint before a fetch #PF ----
        SET_GATE 1, db_handler
        mov     dword ptr [3FFFFCh], 0B0909090h    ; 3FFFFFh: mov al, imm8 again (the imm8 at 400000h)
        mov     eax, 3FFFFFh
        mov     dr0, eax
        mov     eax, 1                             ; L0, execute, one byte
        mov     dr7, eax
        TRY     c20
        mov     eax, 3FFFFFh
        jmp     eax
        CATCH   c20, 14, 0, 20
        xor     eax, eax
        mov     dr7, eax
        cmp     dword ptr [db_count], 1
        CHECK   e, 21
        cmp     dword ptr [db_eip], 3FFFFFh
        CHECK   e, 22
        cmp     dword ptr [last_cr2], 400000h
        CHECK   e, 23

; ---- 24-25: single-stepping onto a page-crossing store ----
        mov     dword ptr [db_count], 0
        invlpg  [641000h]                          ; (the next page's entry not in the TLB: a walk for the check)
        pushfd
        or      dword ptr [esp], 100h
        popfd                                      ; TF from here: a trap after each instruction
        mov     dword ptr [640FFEh], 12345678h     ; across 640FFEh-641001h
        pushfd
        and     dword ptr [esp], NOT 100h
        popfd                                      ; (TF clear after it: its own trap is the last)
        cmp     dword ptr [640FFEh], 12345678h
        CHECK   e, 24
        cmp     dword ptr [db_count], 4            ; the store, PUSHFD, AND, POPFD
        CHECK   e, 25
        PASS

; the #DB handler: count, the return EIP (its frame has RF set: the IRET lets the instruction run)
db_handler:
        inc     dword ptr ss:[db_count]
        push    eax
        mov     eax, [esp + 4]
        mov     ss:[db_eip], eax
        xor     eax, eax
        mov     dr6, eax
        pop     eax
        iretd

        .DATA
db_count DD     0
db_eip  DD      0
        .CODE

; (relative calls: port T reads their target pair)
near_700000 EQU 700000h
near_7FFFFC EQU 7FFFFCh
