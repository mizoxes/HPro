; tb/core/events.asm: M6c1's events against the model at every retirement (`make core_system`, 8 buses), through
; HSoC's testlib (its IDT's interrupt gates to one handler that records the event and IRETs to the armed label):
; #DE (a zero divisor, a quotient past its size, IDIV's at its signed range's ends), #UD (UD2, the removed DAA and
; LMSW, 67h; not LOCK where it may not be: ignored, the model's; nor 82h, 80h's alias), INT n of several
; vectors, INT 3, INTO with OF set and clear, IF set (an interrupt gate clears it, a trap gate keeps it, IRET
; restores it); a delivery's code descriptor with its accessed bit clear (its long form: INT n's, and a
; fault's, whose pseudo instruction is put in again); the pushed EFLAGS from flags in flight; IRET with 66h,
; and to the next instruction setting DF; the frames each leaves below ESP compared in memory at the end (the
; pushed EFLAGS with a fault's RF).
    INCLUDE "testlib.inc"

tests:
    sti                                    ; (no interrupt comes: IF only as the flags show it)
    mov esi, 12345678h                     ; (kept across each event)
    xor ecx, ecx
    mov eax, 1
    xor edx, edx
    TRY de0
    div ecx                                ; a zero divisor
    CATCH de0, 0, -1, 1
    mov edx, 2                             ; EDX:EAX / 2 past 32 bits
    mov ecx, 2
    TRY de1
    div ecx
    CATCH de1, 0, -1, 2
    mov ax, 0FF00h                         ; AX / 2: 7F80h, past a byte
    mov cl, 2
    TRY de2
    div cl
    CATCH de2, 0, -1, 3
    mov ax, -256                           ; IDIV: -128 fits, +128 doesn't
    mov cl, 2
    idiv cl
    mov ax, 256
    TRY de3
    idiv cl
    CATCH de3, 0, -1, 4
    mov dx, 0FFFFh                         ; DX:AX = -65536 / 2 = -32768 fits; / -2 = 32768 doesn't
    mov ax, 0
    mov cx, 2
    idiv cx
    mov dx, 0FFFFh
    mov ax, 0
    mov cx, -2
    TRY de4
    idiv cx
    CATCH de4, 0, -1, 5
    mov edx, 80000000h                     ; the most negative 64-bit dividend by -1
    xor eax, eax
    mov ecx, -1
    TRY de5
    idiv ecx
    CATCH de5, 0, -1, 6
    TRY ud0
    ud2
    CATCH ud0, 6, -1, 7
    TRY ud1
    DB 27h                                 ; DAA (removed)
    CATCH ud1, 6, -1, 8
    TRY ud4
    DB 67h, 8Bh, 0C1h                      ; 67h MOV EAX, ECX (67h removed)
    CATCH ud4, 6, -1, 21
    TRY ud2b
    DB 0Fh, 01h, 0F0h                      ; LMSW AX (removed)
    CATCH ud2b, 6, -1, 9
    mov ecx, 5
    DB 0F0h, 8Bh, 0C1h                     ; LOCK MOV EAX, ECX (LOCK ignored)
    cmp eax, 5
    CHECK e, 10
    DB 82h, 0C1h, 3                        ; ADD CL, 3 (82h: 80h's alias, the model's)
    cmp ecx, 8
    CHECK e, 23
    mov al, 7Fh                            ; (OF, SF and AF, then SF and PF just before, from a load of a line
    add al, 1                              ; not yet cached: the pushed EFLAGS reads the flags in flight, and
    TRY int0                               ; IRET restores them, compared at its retirement)
    mov edx, 80000000h
    add edx, dword ptr ds:[2F000h]
    int 20h
    CATCH int0, 20h, -1, 11
    TRY int1
    int 0FFh
    CATCH int1, 0FFh, -1, 12
    TRY int2
    int 80h
    CATCH int2, 80h, -1, 13
    TRY int3b
    int3
    CATCH int3b, 3, -1, 14
    mov al, 7Fh                            ; INTO: OF set, then clear
    add al, 1
    TRY into0
    into
    CATCH into0, 4, -1, 15
    mov al, 1
    add al, 1
    into
    mov byte ptr [idt + 22h * 8 + 5], 0EFh   ; INT 22h through a trap gate (IF kept)
    TRY int5
    int 22h
    CATCH int5, 22h, -1, 20
    mov word ptr [idt + 21h * 8 + 2], CONF0   ; INT 21h through CONF0, whose accessed bit is clear
    TRY int4
    int 21h
    CATCH int4, 21h, -1, 16
    mov word ptr [idt + 2], CODE1M         ; #DE through CODE1M, the same
    xor ecx, ecx
    TRY de6
    div ecx
    CATCH de6, 0, -1, 17
    mov word ptr [idt + 2], CODE0
    DB 66h, 9Ch                            ; IRETW: FLAGS, CS and IP, each a word
    DB 66h, 0Eh
    DB 66h, 68h
    DW OFFSET iretw_back
    DB 66h, 0CFh
    FAIL 18
iretw_back:
    cmp esi, 12345678h
    CHECK e, 19
    mov esi, 2000h
    pushfd                                 ; IRET to the next instruction (the decoder's guess for its jump)
    or dword ptr [esp], 400h               ; with DF set: its jump redirects anyway (the decoded DF)
    push cs
    push OFFSET iret_next
    iretd
iret_next:
    lodsb
    cld
    cmp esi, 1FFFh
    CHECK e, 22
    mov esi, 12345678h
    PASS
