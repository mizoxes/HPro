; testlib.inc: the self-checking test programs' common part (HASM, MASM syntax). A program includes it
; first, then writes its checks after the label `tests`, and ends with PASS.
;
; It provides:
;   - a GDT (the selectors below), loaded, with CS, DS, ES, FS, GS, SS reloaded;
;   - an IDT whose 256 gates go to one handler that records the event (last_vector, last_code, last_eip,
;     last_cs, last_cr2, events) and resumes at `recover` if a check armed it, else fails with check 9999;
;   - a TSS with the ring 0 stack, loaded in TR;
;   - TRY / CATCH, to check that one instruction raises an expected fault;
;   - CHECK, FAIL, PASS, PUTC.
; A program that sets LIB_FLAT (`LIB_FLAT = 1` before the INCLUDE) keeps TR and the segments as reset made
; them, flat ring 0 with selectors 0: for programs that run before the segment loads (step 3's stage A).
; The code starts at 0, the data (.DATA) at 10000h.
; The debug window (spec section 8): OUT 80h, AL a character; OUT 84h, EAX the result.

        jmp     lib_start

; ---- selectors ----
CODE0     EQU   08h             ; ring 0 code, flat
DATA0     EQU   10h             ; ring 0 data, flat
CODE3     EQU   1Bh             ; ring 3 code, flat (RPL 3)
DATA3     EQU   23h             ; ring 3 data, flat (RPL 3)
TSSSEL    EQU   28h
SMALL0    EQU   30h             ; ring 0 data, base 100000h, limit 0FFFh
DOWN0     EQU   38h             ; ring 0 expand-down data, base 200000h, limit 0FFFh (32-bit)
CONF0     EQU   40h             ; ring 0 conforming code, flat
RO0       EQU   48h             ; ring 0 read-only data, flat
NP0       EQU   50h             ; ring 0 data, not present
XO0       EQU   58h             ; ring 0 execute-only code, flat
CODE16    EQU   60h             ; ring 0 16-bit code (rejected: no 16-bit segments)
DATA2     EQU   6Ah             ; ring 2 data, flat (RPL 2)
GATE0     EQU   70h             ; a call gate (rejected: no gates in the GDT)
STACK0LIM EQU   78h             ; ring 0 stack, limit 7FFFFh (G): the top of the stack at 80000h
CODE1M    EQU   80h             ; ring 0 code, base 0, limit 0FFFFFh (1 MB, byte granular)
GDT_LAST  EQU   80h

STACK0_TOP EQU  80000h          ; ring 0's stack
STACK3_TOP EQU  70000h          ; ring 3's

; ---- macros ----
PUTC    MACRO   c
        push    eax
        mov     al, c
        out     80h, al
        pop     eax
        ENDM

; fail with check number n
FAIL    MACRO   n
        mov     eax, n
        jmp     lib_fail
        ENDM

; fails n unless the flags satisfy the condition cc (e.g. CHECK e, 3 after CMP)
CHECK   MACRO   cc, n
        LOCAL   holds
        j&cc    holds
        FAIL    n
holds:
        ENDM

; TRY label: the next instruction should fault; CATCH label, vector, code, n checks that it did, with that
; vector and error code (code -1: none checked)
TRY     MACRO   label
        mov     dword ptr [recover], OFFSET label
        mov     dword ptr [last_vector], 0FFFFFFFFh
        ENDM
CATCH   MACRO   label, vector, code, n
        mov     dword ptr [recover], 0
        FAIL    n
label:
        cmp     dword ptr [last_vector], vector
        CHECK   e, n
        IF      code + 1
        cmp     dword ptr [last_code], code
        CHECK   e, n
        ENDIF
        ENDM

; points the IDT's gate `vector` at `target` (a 32-bit interrupt gate, DPL 3, ring 0)
SET_GATE MACRO  vector, target
        mov     eax, OFFSET target
        mov     word ptr [idt + vector * 8], ax
        shr     eax, 16
        mov     word ptr [idt + vector * 8 + 6], ax
        ENDM

PASS    MACRO
        xor     eax, eax
        out     84h, eax
        hlt
        ENDM

; ---- the start: tables, segments, the stack ----
lib_start:
        mov     esp, STACK0_TOP
        lgdt    fword ptr [gdt_pointer]
        lidt    fword ptr [idt_pointer]
        ; the IDT's gates: interrupt gates to the stubs, DPL 3 (INT n from any ring)
        mov     ecx, 0
lib_gate:
        mov     eax, ecx
        shl     eax, 4                          ; (each stub 16 bytes)
        add     eax, OFFSET lib_stubs
        mov     edx, eax
        and     eax, 0FFFFh
        or      eax, CODE0 SHL 16
        and     edx, 0FFFF0000h
        or      edx, 0EE00h                     ; P, DPL 3, 32-bit interrupt gate
        mov     [idt + ecx * 8], eax
        mov     [idt + ecx * 8 + 4], edx
        inc     ecx
        cmp     ecx, 256
        jne     lib_gate
        ; the TSS's descriptor: base = tss, limit 103
        mov     eax, OFFSET tss
        mov     word ptr [gdt + TSSSEL + 2], ax
        shr     eax, 16
        mov     byte ptr [gdt + TSSSEL + 4], al
        mov     byte ptr [gdt + TSSSEL + 7], ah
        IFNDEF  LIB_FLAT
        mov     ax, TSSSEL
        ltr     ax
        ; the segments
        jmp     CODE0:lib_segments
lib_segments:
        mov     ax, DATA0
        mov     ds, ax
        mov     es, ax
        mov     fs, ax
        mov     gs, ax
        mov     ss, ax
        mov     esp, STACK0_TOP
        ENDIF
        jmp     tests

; (at CPL 3 the OUT itself faults: the handler then reports `failing`)
lib_fail:
        mov     ss:[failing], eax
        out     84h, eax
        hlt
        jmp     lib_fail

; ---- the event handler ----
; each stub (16 bytes): push a dummy error code if the CPU pushes none, push the vector
        ALIGN   16
lib_stubs:
v = 0
        REPT    256
        ALIGN   16
        IF      (v EQ 8) OR ((v GE 10) AND (v LE 14)) OR (v EQ 17)
        nop
        nop
        ELSE
        push    -1                              ; (2 bytes)
        ENDIF
        push    v                               ; (2 bytes for v < 128, 5 otherwise)
        jmp     lib_handler
v = v + 1
        ENDM

lib_handler:
        push    eax
        mov     eax, [esp + 4]
        mov     ss:[last_vector], eax
        mov     eax, [esp + 8]
        mov     ss:[last_code], eax
        mov     eax, [esp + 12]
        mov     ss:[last_eip], eax
        mov     eax, [esp + 16]
        mov     ss:[last_cs], eax
        mov     eax, cr2
        mov     ss:[last_cr2], eax
        inc     dword ptr ss:[events]
        mov     eax, ss:[recover]
        test    eax, eax
        jz      lib_unexpected
        mov     [esp + 12], eax                 ; resume at the armed label
        mov     dword ptr ss:[recover], 0
        pop     eax
        add     esp, 8                          ; the vector and the error code
        iret
lib_unexpected:
        mov     eax, ss:[failing]
        test    eax, eax
        jnz     lib_report
        mov     eax, 9999                       ; an event no check expected
lib_report:
        out     84h, eax
        hlt

; ---- data ----
        .DATA
        ORG     10000h
        ALIGN   8
gdt     DD      0, 0                            ; 00 null
        DD      0000FFFFh, 00CF9A00h            ; 08 ring 0 code
        DD      0000FFFFh, 00CF9200h            ; 10 ring 0 data
        DD      0000FFFFh, 00CFFA00h            ; 18 ring 3 code
        DD      0000FFFFh, 00CFF200h            ; 20 ring 3 data
        DD      00000067h, 00008900h            ; 28 TSS (base filled in)
        DD      00000FFFh, 00409210h            ; 30 small data, base 100000h, limit FFF
        DD      00000FFFh, 00409620h            ; 38 expand-down data, base 200000h, limit FFF, B
        DD      0000FFFFh, 00CF9E00h            ; 40 conforming code
        DD      0000FFFFh, 00CF9000h            ; 48 read-only data
        DD      0000FFFFh, 00CF1200h            ; 50 data, not present
        DD      0000FFFFh, 00CF9800h            ; 58 execute-only code
        DD      0000FFFFh, 008F9A00h            ; 60 16-bit code
        DD      0000FFFFh, 00CFD200h            ; 68 ring 2 data
        DD      00080000h, 0000EC00h            ; 70 a call gate
        DD      0000007Fh, 00C09200h            ; 78 ring 0 stack: limit 7Fh pages (7FFFFh), G, B
        DD      0000FFFFh, 004F9A00h            ; 80 ring 0 code, limit 0FFFFFh bytes
gdt_end:
gdt_pointer DW  gdt_end - gdt - 1
        DD      gdt
        ALIGN   8
idt     DB      256 * 8 DUP (0)
idt_pointer DW  256 * 8 - 1
        DD      idt
        ALIGN   4
tss     DD      0
        DD      STACK0_TOP                      ; ESP0
        DD      DATA0                           ; SS0
        DB      104 - 12 DUP (0)
recover     DD  0
last_vector DD  0
last_code   DD  0
last_eip    DD  0
last_cs     DD  0
events      DD  0
failing     DD  0
last_cr2    DD  0
        .CODE
