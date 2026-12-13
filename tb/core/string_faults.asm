; tb/core/string_faults.asm: M6c3a's faults inside a REP string, against the model at every retirement (`make
; core_system`, 8 buses), through HSoC's testlib. The model steps a REP string an element at a time, so at a
; fault ECX, ESI and EDI are the faulting element's and the elements before it are written: REP STOSD into
; SMALL0 across its limit (and again with ECX a MOV's, predicted, after runs that fit), REP MOVSB from FS past
; its limit, REP STOSB down an expand-down segment past its limit, REP MOVSD from SS past STACK0LIM's (#SS),
; REP LODSD, REPE CMPSB (its registers moved each element), REP MOVSD in pairs (the pointers 8-aligned) across
; the limit; a first element already past the limit (ECX kept), and none with ECX 0; ES loaded just before
; its REP (the setup waits for it); a read-only destination; down past offset 0; up a 16-bit expand-down
; segment past FFFFh.
        INCLUDE "testlib.inc"
tests:
        cld
        mov ax, SMALL0
        mov es, ax
        ; REP STOSD across SMALL0's limit: four elements written, the fifth faults
        mov dword ptr es:[0FECh], 0
        mov eax, 11223344h
        mov edi, 0FF0h
        mov ecx, 10
        TRY s0
        rep stosd
        CATCH s0, 13, 0, 1
        cmp ecx, 6
        CHECK e, 2
        cmp edi, 1000h
        CHECK e, 3
        cmp dword ptr es:[0FFCh], 11223344h
        CHECK e, 4
        cmp dword ptr es:[0FECh], 0
        CHECK e, 5
        ; the same REP STOSD, run three times fitting (its batch then predicted), then with ECX past the limit
        mov esi, 3
s_again:
        mov edi, 0FE0h
        mov ecx, 8
        call stos_run
        dec esi
        jnz s_again
        mov edi, 0FE0h
        mov ecx, 12                            ; (a MOV's: the batch predicted, its check clipping it)
        TRY s1
        call stos_run
        CATCH s1, 13, 0, 6
        add esp, 4                             ; (the call's return address)
        cmp ecx, 4
        CHECK e, 8
        cmp edi, 1000h
        CHECK e, 9
        ; REP MOVSB from FS past SMALL0's limit: six bytes moved
        mov ax, SMALL0
        mov fs, ax
        mov ax, DATA0
        mov es, ax
        mov dword ptr fs:[0FF8h], 04030201h
        mov dword ptr fs:[0FFCh], 08070605h
        mov dword ptr [buffer], 0
        mov dword ptr [buffer + 4], 0
        mov esi, 0FFAh
        mov edi, OFFSET buffer
        mov ecx, 20
        TRY m0
        DB 64h                                 ; (FS)
        rep movsb
        CATCH m0, 13, 0, 10
        cmp ecx, 14
        CHECK e, 11
        cmp esi, 1000h
        CHECK e, 12
        cmp edi, OFFSET buffer + 6
        CHECK e, 13
        cmp dword ptr [buffer], 06050403h
        CHECK e, 14
        cmp dword ptr [buffer + 4], 0807h
        CHECK e, 15
        ; REP STOSB down DOWN0 (expand-down: its offsets above FFFh) past its limit: six bytes, then FFFh faults
        mov ax, DOWN0
        mov es, ax
        std
        mov al, 5Ah
        mov edi, 1005h
        mov ecx, 10
        TRY d0
        rep stosb
        CATCH d0, 13, 0, 16
        cld
        cmp ecx, 4
        CHECK e, 17
        cmp edi, 0FFFh
        CHECK e, 18
        cmp byte ptr es:[1000h], 5Ah
        CHECK e, 19
        ; REP MOVSD from SS past STACK0LIM's limit: #SS(0) at the fifth element
        mov ax, DATA0
        mov es, ax
        mov ax, STACK0LIM
        mov ss, ax
        mov esi, 7FFF0h
        mov edi, OFFSET buffer
        mov ecx, 8
        TRY k0
        DB 36h                                 ; (SS)
        rep movsd
        CATCH k0, 12, 0, 20
        mov ax, DATA0
        mov ss, ax
        cmp ecx, 4
        CHECK e, 21
        cmp esi, 80000h
        CHECK e, 22
        cmp edi, OFFSET buffer + 16
        CHECK e, 23
        ; REP LODSD from FS past the limit
        mov esi, 0FF4h
        mov ecx, 5
        TRY l0
        DB 64h                                 ; (FS)
        rep lodsd
        CATCH l0, 13, 0, 24
        cmp ecx, 2
        CHECK e, 25
        cmp esi, 1000h
        CHECK e, 26
        cmp eax, 08070605h
        CHECK e, 27
        ; REPE CMPSB against ES past SMALL0's limit (equal bytes: its fourth element faults)
        mov ax, SMALL0
        mov es, ax
        mov dword ptr es:[0FFCh], 0
        mov dword ptr [buffer], 0
        mov esi, OFFSET buffer
        mov edi, 0FFDh
        mov ecx, 10
        TRY c0
        repe cmpsb
        CATCH c0, 13, 0, 28
        cmp ecx, 7
        CHECK e, 29
        cmp edi, 1000h
        CHECK e, 30
        ; REP MOVSD in pairs (both pointers 8-aligned) across SMALL0's limit: eight elements, the ninth faults
        mov esi, OFFSET pattern
        mov edi, 0FE0h
        mov ecx, 16
        TRY p0
        rep movsd
        CATCH p0, 13, 0, 31
        cmp ecx, 8
        CHECK e, 32
        cmp edi, 1000h
        CHECK e, 33
        cmp esi, OFFSET pattern + 32
        CHECK e, 34
        cmp dword ptr es:[0FFCh], 8
        CHECK e, 35
        ; the first element past the limit: ECX kept; and ECX 0: no element, no fault
        mov edi, 1000h
        mov ecx, 3
        TRY f0
        rep stosd
        CATCH f0, 13, 0, 36
        cmp ecx, 3
        CHECK e, 37
        xor ecx, ecx
        rep stosd
        cmp edi, 1000h
        CHECK e, 38
        ; ES loaded just before (the setup waits for the load to commit), DATA0's limit then SMALL0's
        mov ax, DATA0
        mov es, ax
        mov edi, 0FF8h
        mov ecx, 4
        mov ax, SMALL0
        mov es, ax
        TRY e0
        rep stosd
        CATCH e0, 13, 0, 39
        cmp ecx, 2
        CHECK e, 40
        ; a read-only destination: its first element faults (a write), ECX kept
        mov ax, RO0
        mov es, ax
        mov edi, OFFSET buffer
        mov ecx, 4
        TRY r0
        rep stosd
        CATCH r0, 13, 0, 41
        cmp ecx, 4
        CHECK e, 42
        ; down from 2 in SMALL0: three bytes, then offset FFFFFFFFh (past the limit) faults
        mov ax, SMALL0
        mov es, ax
        std
        mov edi, 2
        mov ecx, 8
        TRY w0
        rep stosb
        CATCH w0, 13, 0, 43
        cld
        cmp ecx, 5
        CHECK e, 44
        cmp edi, 0FFFFFFFFh
        CHECK e, 45
        ; up a 16-bit expand-down segment (DOWN0 with B clear: its top FFFFh): four bytes, then 10000h faults
        and byte ptr [gdt + DOWN0 + 6], 0BFh
        mov ax, DOWN0
        mov es, ax
        mov edi, 0FFFCh
        mov ecx, 8
        TRY t0
        rep stosb
        CATCH t0, 13, 0, 46
        or byte ptr [gdt + DOWN0 + 6], 40h
        cmp ecx, 4
        CHECK e, 47
        cmp edi, 10000h
        CHECK e, 48
        mov ax, DATA0
        mov es, ax
        mov fs, ax
        PASS

stos_run:
        rep stosd
        ret

        .DATA
        ALIGN 8
buffer  DD 0, 0, 0, 0, 0, 0, 0, 0
pattern DD 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16
