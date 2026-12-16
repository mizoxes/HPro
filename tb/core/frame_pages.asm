; tb/core/frame_pages.asm: M6e's frames that page-fault midway, against the model at every retirement
; (`make core_system`, 8 buses), through HSoC's testlib. At ring 3, so each #PF's own frame goes on ring 0's
; stack, with ESP 4 bytes above a page that isn't present: a far CALL's frame (CS's push written, EIP's
; faults), ENTER L=1's (EBP's, then the frame pointer's) and ENTER L=3's (EBP's, then the first copy's): each
; #PF with CR2 the faulting push's first byte, ESP and EBP kept (x86's rule: the pushes before the faulting
; one stay written, below ESP; the bench gives them to the model, whose write log drops them). ENTER with a
; level then faults on a copy's read (EBP above the page not present), on that read before a push's fault
; (both pages missing: the model's order), on a push to a read-only page, and on a push across into the page
; not present (CR2 its first byte there); ENTER at level 20 faults on an early copy's read and on a late
; copy's push, and runs at levels 20 and 31. First, at
; ring 0, the segment's fault before a page's and the page's before the segment's, as the model reads unit by
; unit: FLDENV through SMALL0 (base 100000h, limit 0FFFh) running past its limit into page 101000h, not
; present (#GP), and with page 100000h not present too (#PF); at ring 3, POPAD through SMALL3 (SMALL0's ring 3
; twin) past its limit the same way (#SS). Then a far CALL whose walk succeeds (a clean
; page: D set by its pushes).
        INCLUDE "testlib.inc"

PD      EQU     300000h                 ; the page directory; its 4 tables follow
PT      EQU     301000h
; CATCH's check after DS is DATA0 again (the event came with DS another segment)
RESTORED_CATCH MACRO vector, code, n
        mov     ax, DATA0
        mov     ds, ax
        mov     dword ptr [recover], 0
        cmp     dword ptr [last_vector], vector
        CHECK   e, n
        cmp     dword ptr [last_code], code
        CHECK   e, n
        ENDM
USER_FLAGS EQU  3002h                   ; IOPL 3 (OUT at ring 3: the verdict)
SMALL3  EQU     88h + 3                 ; ring 3 data, base 100000h, limit 0FFFh (our GDT's, after testlib's)

tests:
        mov     esi, OFFSET gdt                 ; testlib's GDT and ours after it
        mov     edi, OFFSET gdt2
        mov     ecx, (gdt_end - gdt) / 4
        rep movsd
        lgdt    fword ptr [gdt2_pointer]
        mov     edi, PD                 ; identity for 16 MB, A set; 500000h-504FFFh clean, 503000h not present
        mov     ecx, 1024
        xor     eax, eax
        rep     stosd
        mov     dword ptr [PD + 0], PT + 27h
        mov     dword ptr [PD + 4], PT + 1000h + 27h
        mov     dword ptr [PD + 8], PT + 2000h + 27h
        mov     dword ptr [PD + 12], PT + 3000h + 27h
        mov     edi, PT
        mov     eax, 27h
        mov     ecx, 4096
@@:     stosd
        add     eax, 1000h
        loop    @B
        mov     edi, PT + 500h * 4
        mov     eax, 500007h
        mov     ecx, 5
@@:     stosd
        add     eax, 1000h
        loop    @B
        mov     dword ptr [PT + 503h * 4], 503006h
        mov     dword ptr [PT + 501h * 4], 501005h ; read-only
        mov     dword ptr [PT + 101h * 4], 101006h ; not present (SMALL0's next page)
        mov     dword ptr [5000F8h], 0F8F8F8F8h  ; ENTER L=3's copies' frame pointers, below EBP 500100h
        mov     dword ptr [5000FCh], 0FCFCFCFCh
        mov     eax, PD
        mov     cr3, eax
        mov     eax, cr0
        or      eax, 80000000h
        mov     cr0, eax
; ---- 42-45: a segment's fault and a page's in the model's order ----
        TRY     c42                             ; FLDENV's fifth dword past the limit, page 101000h beyond it
        mov     ax, SMALL0                      ; (DS after TRY's writes)
        mov     ds, ax
        fldenv  [0FF0h]
        FAIL    42
c42:    RESTORED_CATCH 13, 0, 42
        mov     dword ptr [PT + 100h * 4], 100006h ; page 100000h not present too: its #PF first
        invlpg  [100000h]
        TRY     c44
        mov     ax, SMALL0
        mov     ds, ax
        fldenv  [0FF0h]
        FAIL    44
c44:    RESTORED_CATCH 14, 0, 44
        cmp     dword ptr [last_cr2], 100FF0h
        CHECK   e, 45
        mov     dword ptr [PT + 100h * 4], 100027h
        invlpg  [100000h]

        SET_GATE 21h, to_ring0
        push    DATA3                   ; to ring 3
        push    STACK3_TOP
        push    USER_FLAGS
        push    CODE3
        push    OFFSET ring3
        iretd
ring3:
        mov     ax, DATA3
        mov     ds, ax
        mov     es, ax

; ---- 1-4: a far CALL's frame ----
        mov     esp, 504004h
        TRY     c1
        call    CODE3:never
        CATCH   c1, 14, 6, 1
        cmp     dword ptr [last_cr2], 503FFCh
        CHECK   e, 2
        cmp     esp, 504004h
        CHECK   e, 4

; ---- 5-9: ENTER L=1's ----
        mov     ebp, 12345678h
        TRY     c5
        enter   8, 1
        CATCH   c5, 14, 6, 5
        cmp     dword ptr [last_cr2], 503FFCh
        CHECK   e, 6
        cmp     ebp, 12345678h
        CHECK   e, 8
        cmp     esp, 504004h
        CHECK   e, 9

; ---- 10-14: ENTER L=3's ----
        mov     ebp, 500100h
        mov     esp, 504004h
        TRY     c10
        enter   8, 3
        CATCH   c10, 14, 6, 10
        cmp     dword ptr [last_cr2], 503FFCh
        CHECK   e, 11
        cmp     ebp, 500100h
        CHECK   e, 13
        cmp     esp, 504004h
        CHECK   e, 14

; ---- 20-23: a copy's read faults ----
        mov     esp, 505000h
        mov     ebp, 503008h                    ; (the copy's read at 503004h)
        TRY     c20
        enter   8, 2
        CATCH   c20, 14, 4, 20
        cmp     dword ptr [last_cr2], 503004h
        CHECK   e, 21
        cmp     ebp, 503008h
        CHECK   e, 22
        cmp     esp, 505000h
        CHECK   e, 23

; ---- 24-26: that read before the push's fault ----
        mov     esp, 504004h
        TRY     c24
        enter   8, 2
        CATCH   c24, 14, 4, 24
        cmp     dword ptr [last_cr2], 503004h
        CHECK   e, 25

; ---- 27-29: a push to a read-only page ----
        mov     esp, 502004h
        mov     ebp, 500100h
        TRY     c27
        enter   8, 2
        CATCH   c27, 14, 7, 27
        cmp     dword ptr [last_cr2], 501FFCh
        CHECK   e, 28

; ---- 30-32: a push across into the page not present ----
        mov     esp, 504006h                    ; (the copy's push at 503FFEh)
        TRY     c30
        enter   8, 2
        CATCH   c30, 14, 6, 30
        cmp     dword ptr [last_cr2], 503FFEh
        CHECK   e, 31

; ---- 40-41: POPAD's fifth pop past SMALL3's limit, page 101000h beyond it ----
        mov     ax, SMALL3
        mov     ss, ax
        mov     esp, 0FF0h
        mov     edi, 11111111h
        TRY     c40
        popad
        CATCH   c40, 12, 0, 40
        mov     ax, DATA3
        mov     ss, ax
        cmp     edi, 11111111h
        CHECK   e, 41

; ---- 50-57: ENTER at level 20: a fault on an early copy's read, and on a late copy's push ----
        mov     esp, 505000h
        mov     ebp, 504010h                    ; (the fifth copy's read at 503FFCh)
        TRY     c50
        enter   8, 20
        CATCH   c50, 14, 4, 50
        cmp     dword ptr [last_cr2], 503FFCh
        CHECK   e, 51
        mov     esp, 504044h                    ; (the 16th copy's push at 503FFCh)
        mov     ebp, 500200h
        TRY     c54
        enter   8, 20
        CATCH   c54, 14, 6, 54
        cmp     dword ptr [last_cr2], 503FFCh
        CHECK   e, 55
        cmp     ebp, 500200h
        CHECK   e, 57

; ---- 58-59: ENTER at levels 20 and 31 ----
        mov     esp, 505000h
        enter   8, 20
        leave
        cmp     esp, 505000h
        CHECK   e, 58
        enter   12, 31
        leave
        cmp     ebp, 500200h
        CHECK   e, 59

; ---- 15-16: a far CALL whose walk succeeds ----
        mov     esp, 502008h
        call    CODE3:returning
        cmp     esp, 502008h
        CHECK   e, 15
        mov     eax, [PT + 502h * 4]
        and     eax, 60h
        cmp     eax, 60h
        CHECK   e, 16

        mov     dword ptr [resume0], OFFSET done   ; back to ring 0
        int     21h
        FAIL    17
done:
        PASS

never:
        FAIL    18
returning:
        retf
; at ring 0 from ring 3's INT 21h: on at `resume0` with the ring 0 segments and stack
to_ring0:
        mov     ax, DATA0
        mov     ds, ax
        mov     es, ax
        mov     esp, STACK0_TOP
        jmp     dword ptr [resume0]

        .DATA
resume0 DD      0
        ALIGN   8
gdt2    DB      gdt_end - gdt DUP (0)           ; testlib's, copied
        DD      00000FFFh, 0040F210h            ; 88 ring 3 data, base 100000h, limit 0FFFh
gdt2_end:
gdt2_pointer DW gdt2_end - gdt2 - 1
        DD      gdt2
