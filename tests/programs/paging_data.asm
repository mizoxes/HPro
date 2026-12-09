; paging_data.asm: the data side of paging (stage E; ~/HSoC/docs/notes/paging.md) against
; the i486's rules: a walk's A and D writes seen through the data cache, a
; store crossing into the next page, a locked read-modify-write, INVLPG and a
; CR3 reload, a PCD page, an event's frame pushes that walk, and the PCD and
; PWT pins on every kind of cycle (the bus checker's, tb/cpu/page_bits.h). Identity
; mapping of the first 16 MB with A already set in every entry, so fetches
; (the code side) change no entry; the pages tested start clean:
; 0x500000-0x50A000 present, writable, user, A = D = 0, but 0x503000 not present.
        INCLUDE "testlib.inc"

PD EQU 300000h                                  ; the page directory; its 4 tables follow
PT EQU 301000h

tests:
        mov     edi, PD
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
        mov     edi, PT + 500h * 4              ; the clean pages
        mov     eax, 500007h
        mov     ecx, 11
@@:     stosd
        add     eax, 1000h
        loop    @B
        mov     dword ptr [PT + 503h * 4], 503006h ; not present
        mov     dword ptr [PT + 305h * 4], 30503Fh ; 90-99's second table and directory: mapped with PCD and PWT,
        mov     dword ptr [PT + 306h * 4], 30603Fh ; the bits their walk cycles carry
        mov     dword ptr [PT + 600h * 4], 60002Fh ; 90-99's pages: PWT,
        mov     dword ptr [PT + 601h * 4], 60103Fh ; PCD and PWT,
        mov     dword ptr [PT + 602h * 4], 602037h ; PCD (each frame one pair from the start: the checker's
                                                ; pairs only accumulate, so a later change would allow both)
        mov     dword ptr [500FFCh], 11223344h  ; (written before paging: markers)
        mov     dword ptr [502FFCh], 55667788h
        mov     dword ptr [507000h], 0A7A7A7A7h
        mov     dword ptr [508000h], 0B8B8B8B8h
        mov     eax, PD
        mov     cr3, eax
        mov     eax, cr0
        or      eax, 80000000h
        mov     cr0, eax

; ---- 1-9: a walk's A and D writes while the page table's line is in the data cache ----
        mov     eax, [PT + 500h * 4]            ; (the line cached)
        test    eax, 60h
        CHECK   z, 1
        mov     eax, [500000h]                  ; the walk sets A behind the cache
        mov     eax, [PT + 500h * 4]
        and     eax, 60h
        cmp     eax, 20h
        CHECK   e, 2
        mov     dword ptr [500000h], 9          ; D
        mov     eax, [PT + 500h * 4]
        and     eax, 60h
        cmp     eax, 60h
        CHECK   e, 3

; ---- 10-19: a store crossing into the next page ----
        TRY     c10
        mov     dword ptr [502FFEh], 0AABBCCDDh ; the next page not present: #PF, code 2
        CATCH   c10, 14, 2, 10
        cmp     dword ptr [last_cr2], 503000h   ; CR2: the next page's first byte
        CHECK   e, 11
        cmp     dword ptr [502FFCh], 55667788h  ; nothing written
        CHECK   e, 12
        mov     eax, [PT + 502h * 4]            ; the first page's walk ran (the model's: every byte translated first)
        and     eax, 60h
        cmp     eax, 60h
        CHECK   e, 13
        mov     dword ptr [504FFEh], 0AABBCCDDh ; both present, both clean: both get D
        cmp     word ptr [504FFEh], 0CCDDh
        CHECK   e, 14
        cmp     word ptr [505000h], 0AABBh
        CHECK   e, 15
        mov     eax, [PT + 504h * 4]
        and     eax, [PT + 505h * 4]
        and     eax, 60h
        cmp     eax, 60h
        CHECK   e, 16
        mov     eax, [500FFEh]                  ; a load crossing into a clean page: A only
        mov     eax, [PT + 501h * 4]
        and     eax, 60h
        cmp     eax, 20h
        CHECK   e, 17

; ---- 20-29: a locked read-modify-write on a clean page ----
        mov     eax, 12345678h
        xchg    dword ptr [506000h], eax
        test    eax, eax
        CHECK   z, 20
        cmp     dword ptr [506000h], 12345678h
        CHECK   e, 21
        mov     eax, [PT + 506h * 4]
        and     eax, 60h
        cmp     eax, 60h
        CHECK   e, 22

; ---- 30-39: INVLPG and a CR3 reload ----
        cmp     dword ptr [507000h], 0A7A7A7A7h ; (the TLB holds 0x507000 -> its own frame)
        CHECK   e, 30
        mov     dword ptr [PT + 507h * 4], 508007h
        invlpg  [507000h]
        cmp     dword ptr [507000h], 0B8B8B8B8h ; the new frame
        CHECK   e, 31
        mov     dword ptr [PT + 507h * 4], 507007h
        mov     eax, cr3
        mov     cr3, eax                        ; flushes
        cmp     dword ptr [507000h], 0A7A7A7A7h
        CHECK   e, 32

; ---- 40-49: a PCD page (no line kept; the model can't see it, the values can) ----
        mov     dword ptr [PT + 509h * 4], 509017h
        invlpg  [509000h]
        mov     dword ptr [509010h], 0C0FFEEh
        cmp     dword ptr [509010h], 0C0FFEEh
        CHECK   e, 40
        mov     eax, [PT + 509h * 4]
        and     eax, 60h
        cmp     eax, 60h
        CHECK   e, 41

; ---- 50-59: an event's frame pushes walk (a stall inside the delivery: no instruction to restart) ----
        SET_GATE 58h, int58
        mov     ebx, esp
        mov     esp, 50B000h                    ; the top of the clean page 0x50A000
        int     58h
        mov     esp, ebx
        mov     eax, [PT + 50Ah * 4]
        and     eax, 60h
        cmp     eax, 60h
        CHECK   e, 50
        cmp     word ptr [50AFF8h], CODE0       ; the frame (no ring change): EIP, CS, EFLAGS
        CHECK   e, 51

; ---- 60-69: POPAD running into a not-present page: #PF before any register is written (PRM 9.2: a fault
; leaves the registers as they were before the instruction) ----
        mov     dword ptr [502FF0h], 0A1A1A1A1h ; (four pops from page 0x502000, the fifth from 0x503000)
        mov     dword ptr [502FF4h], 0A2A2A2A2h
        mov     dword ptr [502FF8h], 0A3A3A3A3h
        mov     dword ptr [502FFCh], 0A4A4A4A4h
        mov     ebx, esp
        mov     esp, 502FF0h
        mov     edi, 11111111h
        mov     esi, 22222222h
        mov     ebp, 33333333h
        TRY     c60
        popad
        CATCH   c60, 14, 0, 60
        cmp     edi, 11111111h
        CHECK   e, 61
        cmp     esi, 22222222h
        CHECK   e, 62
        cmp     ebp, 33333333h
        CHECK   e, 63
        cmp     esp, 502FF0h
        CHECK   e, 64
        mov     esp, ebx
        cmp     dword ptr [last_cr2], 503000h   ; CR2: the next page's first byte
        CHECK   e, 65

; ---- 70-79: a store that faults keeps the stores before it (HSoC D84: the i486's stores go out one by one);
; the registers and the x87 state are as before the instruction ----
        mov     ebx, esp
        mov     esp, 50401Ch                    ; seven pushes on page 0x504000, the eighth (EDI) into 0x503000
                                                ; (the handler's frame and pushes, 24 bytes, stay on page 0x504000)
        mov     eax, 0AAAAAAAAh
        mov     ecx, 0CCCCCCCCh
        mov     edx, 0DDDDDDDDh
        mov     esi, 0BBBBBBBBh                 ; (EBX holds ESP: its push is the fourth)
        TRY     c70
        pushad
        CATCH   c70, 14, 2, 70                  ; a write, not present
        cmp     esp, 50401Ch                    ; ESP as before
        CHECK   e, 71
        mov     esp, ebx
        cmp     dword ptr [last_cr2], 503FFCh   ; the first faulting push's address
        CHECK   e, 72
        cmp     dword ptr [504000h], 0BBBBBBBBh ; ESI's push, the seventh: written (the handler's frame covers
        CHECK   e, 73                           ; the ones above it)
        fninit
        mov     word ptr [fpu_cw], 027Fh        ; a control word FNINIT wouldn't leave
        fldcw   word ptr [fpu_cw]
        TRY     c75
        fnsave  [502FC0h]                       ; 64 bytes on page 0x502000, then 0x503000
        CATCH   c75, 14, 2, 75
        cmp     dword ptr [last_cr2], 503000h
        CHECK   e, 76
        cmp     word ptr [502FC0h], 027Fh       ; the image's control word: written
        CHECK   e, 77
        fnstcw  word ptr [fpu_cw]
        cmp     word ptr [fpu_cw], 027Fh        ; no FNINIT: the x87 state as before
        CHECK   e, 78

; ---- 80-89: an x87 image load running into a not-present page: #PF before any of the state is loaded (its
; first load checks the whole image); the images' control words say 037Fh, the x87's is 027Fh ----
        mov     word ptr [502FF0h], 037Fh       ; FLDENV's image: 28 bytes from 502FF0h, into 0x503000
        TRY     c80
        fldenv  [502FF0h]
        CATCH   c80, 14, 0, 80                  ; a read, not present
        cmp     dword ptr [last_cr2], 503000h
        CHECK   e, 81
        fnstcw  word ptr [fpu_cw]
        cmp     word ptr [fpu_cw], 027Fh        ; nothing loaded
        CHECK   e, 82
        mov     word ptr [502FC0h], 037Fh       ; FRSTOR's image: 108 bytes from 502FC0h
        TRY     c83
        frstor  [502FC0h]
        CATCH   c83, 14, 0, 83
        cmp     dword ptr [last_cr2], 503000h
        CHECK   e, 84
        fnstcw  word ptr [fpu_cw]
        cmp     word ptr [fpu_cw], 027Fh
        CHECK   e, 85

; ---- 90-99: the PCD and PWT pins (the data sheet, 6.2.12; the bus checker holds every bus cycle to the rule):
; a PWT page and a PCD and PWT page, written and read; a load crossing from a PCD page into a plain one (each
; dword with its own page's bits); then CR3 with PCD and PWT on a directory whose second table has them in its
; entry, so a walk's cycles carry CR3's bits at the directory and the entry's at the table, and an I/O cycle
; CR3's. The values are the model's ----
        mov     dword ptr [600010h], 12345678h
        cmp     dword ptr [600010h], 12345678h
        CHECK   e, 90
        mov     dword ptr [601020h], 9ABCDEF0h
        cmp     dword ptr [601020h], 9ABCDEF0h
        CHECK   e, 91
        mov     dword ptr [602FFCh], 0A1B2C3D4h
        mov     dword ptr [603000h], 0E5F60718h
        mov     eax, [602FFEh]                  ; two dwords: the PCD page's, then the plain page's
        cmp     eax, 0718A1B2h
        CHECK   e, 92
        cld
        mov     esi, PT + 1000h                 ; the second table, at 0x305000
        mov     edi, 305000h
        mov     ecx, 1024
        rep     movsd
        mov     esi, PD                         ; the directory, at 0x306000, its second entry with PCD and PWT
        mov     edi, 306000h
        mov     ecx, 1024
        rep     movsd
        mov     dword ptr [306004h], 305000h + 3Fh
        mov     eax, 306018h                    ; CR3 with PCD and PWT (a CR3 write flushes the TLBs)
        mov     cr3, eax
        cmp     dword ptr [601020h], 9ABCDEF0h  ; walks: the directory entry with CR3's bits, the table entry with
        CHECK   e, 93                           ; the directory entry's
        in      al, 61h                         ; a cycle no page maps: CR3's bits
        mov     eax, PD
        mov     cr3, eax
        PASS
fpu_cw  DW      0
int58:
        iretd
