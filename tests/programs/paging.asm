; paging.asm: two-level paging, its protection and its A and D bits, checked
; against the i486's rules (spec §2). Identity mapping of the first 16 MB,
; user and writable, but four pages:
; 0x400000 not present      0x401000 read-only, supervisor
; 0x402000 supervisor       0x403000 read-only, user
        INCLUDE "testlib.inc"

PD EQU 300000h                                  ; the page directory; its 4 tables follow
PT EQU 301000h

tests:
; the tables: PDE k -> PT + k * 4 KB; PTE i -> page i, P | R/W | U/S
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
        mov     dword ptr [PT + 401h * 4], 401001h ; read-only, supervisor
        mov     dword ptr [PT + 402h * 4], 402003h ; supervisor, writable
        mov     dword ptr [PT + 403h * 4], 403005h ; read-only, user
        mov     eax, PD
        mov     cr3, eax
        mov     eax, cr0
        or      eax, 80000000h
        mov     cr0, eax                        ; paging on: the identity map runs on

; ---- 1-9: not present ----
        TRY     c1
        mov     eax, [400010h]                  ; a supervisor read: #PF, code 0
        CATCH   c1, 14, 0, 1
        cmp     dword ptr [last_cr2], 400010h
        CHECK   e, 2
        TRY     c3
        mov     [400020h], eax                  ; a write: code 2
        CATCH   c3, 14, 2, 3
        TRY     c4
        mov     eax, [3FFFFEh]                  ; a dword running into it: CR2 the page's start
        CATCH   c4, 14, 0, 4
        cmp     dword ptr [last_cr2], 400000h
        CHECK   e, 5
        TRY     c6
        mov     eax, 400100h
        jmp     eax                             ; a fetch: #PF at the target
        CATCH   c6, 14, 0, 6
        cmp     dword ptr [last_eip], 400100h
        CHECK   e, 7
        cmp     dword ptr [last_cr2], 400100h
        CHECK   e, 8

; ---- 10-19: write protection in ring 0 ----
        mov     dword ptr [401000h], 55h        ; WP = 0: ring 0 writes a read-only page
        cmp     dword ptr [401000h], 55h
        CHECK   e, 10
        mov     eax, cr0
        or      eax, 10000h                     ; WP
        mov     cr0, eax
        TRY     c11
        mov     dword ptr [401000h], 66h        ; now: #PF, code 3 (present, write)
        CATCH   c11, 14, 3, 11
        cmp     dword ptr [401000h], 55h        ; (nothing written)
        CHECK   e, 12

; ---- 20-29: the accessed and dirty bits ----
        mov     eax, [PT + 500h * 4]
        test    eax, 60h
        CHECK   z, 20                           ; page 0x500000 not touched yet
        mov     eax, [500000h]
        mov     eax, [PT + 500h * 4]
        and     eax, 60h
        cmp     eax, 20h                        ; read: A, not D
        CHECK   e, 21
        mov     dword ptr [500000h], 1
        mov     eax, [PT + 500h * 4]
        and     eax, 60h
        cmp     eax, 60h                        ; written: A and D
        CHECK   e, 22
        test    dword ptr [PD + 4], 20h         ; the PDE's A
        CHECK   nz, 23
        and     dword ptr [PT + 401h * 4], NOT 40h ; (D was set by check 10's write)
        invlpg  [401000h]
        TRY     c24
        mov     dword ptr [401000h], 66h        ; a faulting write sets no D
        CATCH   c24, 14, 3, 24
        test    dword ptr [PT + 401h * 4], 40h
        CHECK   z, 25

; ---- 30-39: user mode ----
        SET_GATE 57h, back_in_ring0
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
        mov     eax, [403000h]                  ; a user read-only page: read
        TRY     c30
        mov     eax, [402000h]                  ; a supervisor page: #PF, code 5 (present, user)
        CATCH   c30, 14, 5, 30
        TRY     c31
        mov     dword ptr [403000h], 1          ; a read-only page: code 7
        CATCH   c31, 14, 7, 31
        TRY     c32
        mov     dword ptr [400000h], 1          ; not present, a user write: code 6
        CATCH   c32, 14, 6, 32
        int     57h
        FAIL    33
back_in_ring0:
        mov     esp, STACK0_TOP
        mov     ax, DATA0
        mov     ds, ax
        mov     es, ax
        mov     ss, ax
; a ring change's stack writes are supervisor: the TSS's ring 0 stack
; may sit in a supervisor page (the next INT from ring 3 would show it)
        PASS
