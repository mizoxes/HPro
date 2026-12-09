; system.asm: segmentation, privilege, far transfers and exceptions, checked
; against the i486's rules (the Programmer's Reference Manual; spec §2).
; Each check has a number, reported if it fails.
        INCLUDE "testlib.inc"

tests:
; ---- 1-9: segment register loads ----
        mov     ax, SMALL0
        mov     es, ax                          ; a valid data segment
        mov     ax, es
        cmp     ax, SMALL0
        CHECK   e, 1
        xor     ax, ax
        mov     fs, ax                          ; null into FS: allowed ...
        TRY     c2
        mov     eax, fs:[0]                     ; ... using it: #GP(0)
        CATCH   c2, 13, 0, 2
        mov     ax, NP0
        TRY     c3
        mov     gs, ax                          ; not present: #NP(selector)
        CATCH   c3, 11, NP0, 3
        mov     ax, 88h                         ; past the GDT's limit: #GP(selector)
        TRY     c4
        mov     gs, ax
        CATCH   c4, 13, 88h, 4
        mov     ax, 0Ch                         ; TI = 1, the LDT, which there isn't: #GP(selector)
        TRY     c5
        mov     gs, ax
        CATCH   c5, 13, 0Ch, 5
        mov     ax, XO0                         ; an execute-only code segment as data: #GP(selector)
        TRY     c6
        mov     gs, ax
        CATCH   c6, 13, XO0, 6
        mov     ax, DATA3                       ; SS: RPL and DPL must be CPL
        TRY     c7
        mov     ss, ax
        CATCH   c7, 13, DATA3 AND 0FFFCh, 7
        mov     ax, RO0                         ; SS: must be writable
        TRY     c8
        mov     ss, ax
        CATCH   c8, 13, RO0, 8
        xor     ax, ax                          ; SS: not null
        TRY     c9
        mov     ss, ax
        CATCH   c9, 13, 0, 9
        mov     ax, STACK0LIM                   ; a valid SS (limit 0x7FFFF)
        mov     ss, ax
        mov     ax, DATA0
        mov     ss, ax

; ---- 10-19: limits and types ----
        mov     ax, SMALL0
        mov     es, ax
        mov     eax, es:[0FFCh]                 ; the last dword: fine
        TRY     c10
        mov     eax, es:[0FFDh]                 ; its last byte past the limit: #GP(0)
        CATCH   c10, 13, 0, 10
        mov     ax, DOWN0
        mov     fs, ax
        mov     eax, fs:[1000h]                 ; expand-down: above the limit is valid
        TRY     c11
        mov     eax, fs:[0FFFh]                 ; at or below it: #GP(0)
        CATCH   c11, 13, 0, 11
        mov     ax, RO0
        mov     gs, ax
        mov     eax, gs:[1000h]                 ; read-only: reads are fine ...
        TRY     c12
        mov     gs:[1000h], eax                 ; ... writes: #GP(0)
        CATCH   c12, 13, 0, 12
        mov     ax, STACK0LIM
        mov     ss, ax
        TRY     c13
        mov     eax, ss:[80000h]                ; an SS-relative access past the limit: #SS(0)
        CATCH   c13, 12, 0, 13
        mov     ax, DATA0
        mov     ss, ax
        mov     ax, DATA0
        mov     es, ax
        mov     fs, ax
        mov     gs, ax

; ---- 20-29: far transfers within ring 0 ----
        jmp     CODE0:c20
        FAIL    20
c20:
        TRY     c21
        jmp     CODE16:c21x                     ; a 16-bit code segment: #GP(selector)
c21x:
        CATCH   c21, 13, CODE16, 21
        TRY     c22
        jmp     GATE0:c22x                      ; a gate: #GP(selector) (no gates in the GDT)
c22x:
        CATCH   c22, 13, GATE0, 22
        call    CODE0:far_routine               ; far CALL and RET
        cmp     eax, 1234h
        CHECK   e, 23
        call    CONF0:far_routine               ; to a conforming segment: CPL unchanged
        cmp     eax, 1234h
        CHECK   e, 24
        TRY     c25
        jmp     DATA0:c25                       ; to a data segment: #GP(selector)
        CATCH   c25, 13, DATA0, 25
; a target past the new CS's limit: the transfer happens, and the fetch
; at the target raises #GP(0) with the target's CS:EIP saved (spec §2)
        TRY     c26
        jmp     CODE1M:100000h
        CATCH   c26, 13, 0, 26
        cmp     dword ptr [last_eip], 100000h
        CHECK   e, 27
        cmp     dword ptr [last_cs], CODE1M
        CHECK   e, 28
        jmp     CODE0:c28_back                  ; (the handler resumed in CODE1M: back to CODE0)
c28_back:

; ---- 30-39: exceptions and software interrupts ----
        xor     ecx, ecx
        TRY     c30
        div     ecx                             ; #DE
        CATCH   c30, 0, -1, 30
        TRY     c31
        DB      27h                             ; DAA: removed, #UD
        CATCH   c31, 6, -1, 31
        TRY     c32
        DB      67h, 90h                        ; the 67h prefix: #UD
        CATCH   c32, 6, -1, 32
        TRY     c33
        DB      0Fh, 00h, 0D0h                  ; LLDT ax: #UD
        CATCH   c33, 6, -1, 33
        TRY     c34
        int3                                    ; a trap: resumes after it
        CATCH   c34, 3, -1, 34
        mov     al, 7Fh
        add     al, 1                           ; OF = 1
        TRY     c35
        into
        CATCH   c35, 4, -1, 35
        TRY     c36
        int     55h
        CATCH   c36, 55h, -1, 36
        mov     eax, [last_cs]
        cmp     eax, CODE0
        CHECK   e, 37

; ---- 40-49: LAR, LSL, VERR, VERW ----
        mov     cx, SMALL0
        lsl     eax, cx
        CHECK   z, 40
        cmp     eax, 0FFFh
        CHECK   e, 41
        lar     eax, cx
        CHECK   z, 42
        cmp     eax, 00409300h                  ; (accessed: the ES load above set it)
        CHECK   e, 43
        mov     cx, GATE0
        lar     eax, cx                         ; a gate: not valid here
        CHECK   nz, 44
        mov     cx, RO0
        verr    cx
        CHECK   z, 45
        verw    cx
        CHECK   nz, 46
        mov     cx, XO0
        verr    cx
        CHECK   nz, 47

; ---- 50-69: ring 3 ----
        SET_GATE 57h, ring0_again               ; the ways back to ring 0
        SET_GATE 58h, ring0_last
; to ring 3 by IRET: SS, ESP, EFLAGS, CS, EIP
        push    DATA3
        push    STACK3_TOP
        pushfd
        push    CODE3
        push    OFFSET ring3
        iretd
ring3:
        mov     ax, cs
        and     ax, 3
        cmp     ax, 3
        CHECK   e, 50
        mov     ax, ds                          ; DS (DPL 0 data) was nulled by the return to ring 3
        cmp     ax, 0
        CHECK   e, 51
        mov     ax, DATA3
        mov     ds, ax
        mov     es, ax
        TRY     c52
        cli                                     ; CPL 3 > IOPL 0: #GP(0)
        CATCH   c52, 13, 0, 52
        TRY     c53
        hlt                                     ; CPL 0 only: #GP(0)
        CATCH   c53, 13, 0, 53
        TRY     c54
        in      al, 60h                         ; CPL > IOPL: #GP(0)
        CATCH   c54, 13, 0, 54
        mov     ax, DATA0
        TRY     c55
        mov     ds, ax                          ; a DPL 0 data segment at CPL 3: #GP(selector)
        CATCH   c55, 13, DATA0, 55
        TRY     c56
        int     56h                             ; through the TSS's ring 0 stack, and back
        CATCH   c56, 56h, -1, 56
        mov     eax, [last_cs]
        cmp     eax, CODE3
        CHECK   e, 57
        mov     ax, cs
        and     ax, 3
        cmp     ax, 3
        CHECK   e, 58
        mov     eax, esp
        cmp     eax, STACK3_TOP
        CHECK   e, 59
        TRY     c60
        mov     eax, cr0                        ; CPL 0 only: #GP(0)
        CATCH   c60, 13, 0, 60
; back to ring 0 through a gate whose handler continues there
        int     57h                             ; to ring0_again, at ring 0
        FAIL    61

ring0_again:
        mov     esp, STACK0_TOP
        mov     ax, DATA0
        mov     ds, ax
        mov     es, ax
        mov     ss, ax
        mov     ax, cs
        and     ax, 3
        CHECK   z, 62

; ---- 70-79: a far RET to an outer level nulls DS..GS a DPL < new CPL ----
        mov     ax, DATA0
        mov     ds, ax
        mov     fs, ax
        push    DATA3                           ; the outer SS, ESP, CS, EIP
        push    STACK3_TOP
        push    CODE3
        push    OFFSET ring3_by_retf
        retf
ring3_by_retf:
        mov     ax, fs
        cmp     ax, 0
        CHECK   e, 70
        mov     ax, ss
        cmp     ax, DATA3
        CHECK   e, 71
        mov     ax, DATA3
        mov     ds, ax
        int     58h                             ; back to ring 0 (redirected like 0x57)
        FAIL    72
ring0_last:
        mov     esp, STACK0_TOP
        mov     ax, DATA0
        mov     ds, ax
        mov     es, ax
        mov     ss, ax
        PASS

far_routine:
        mov     eax, 1234h
        retf
