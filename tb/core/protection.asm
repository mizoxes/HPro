; tb/core/protection.asm: LAR, LSL, VERR, VERW, ARPL, LTR and STR (M6b4) against the model at every retirement,
; TR's selector and hidden part compared (`make core_system`, 8 buses). Each probe on every kind of descriptor
; (code and data at each DPL, conforming, read-only, execute-only, not present, a TSS, a call gate), by
; every selector from 0 to 67h (each RPL, TI clear and set, null ones, past the GDT's limit); register and memory
; operands, 16-bit and 32-bit destinations; a destination kept when ZF is clear; each probe's ZF and value kept
; in memory (compared at the end); a valid descriptor just past the limit. ARPL raising the RPL and not,
; on a register and on memory. LTR (the busy bit set by a locked write), then STR into a register of each size
; and into memory.
_start:
    mov esp, 1FF0h
    lgdt fword ptr [gdt_pointer]
    mov ebx, 3000h
    mov esi, 0                             ; every selector 0 to 67h
    mov edi, 5000h                         ; 16 bytes of results a selector
probe:
    mov ecx, esi
    mov eax, 0AAAAAAAAh                    ; (kept when ZF is clear)
    lar eax, ecx
    setz byte ptr [edi + 8]
    mov edx, 0BBBBBBBBh
    lsl edx, ecx
    setz byte ptr [edi + 9]
    verr cx
    setz byte ptr [edi + 10]
    verw cx
    setz byte ptr [edi + 11]
    mov [edi], eax
    mov [edi + 4], edx
    mov [ebx], cx
    lar ax, word ptr [ebx]                 ; (66h: a word's destination; memory)
    setz byte ptr [edi + 12]
    lsl edx, word ptr [ebx]
    setz byte ptr [edi + 13]
    verr word ptr [ebx]
    setz byte ptr [edi + 14]
    verw word ptr [ebx]
    setz byte ptr [edi + 15]
    xor [edi], eax
    xor [edi + 4], edx
    add edi, 16
    inc esi
    cmp esi, 68h
    jb probe
    mov ax, 0FFFh                          ; ARPL: raised, then not
    mov dx, 2
    arpl ax, dx
    mov dx, 1
    arpl ax, dx
    mov word ptr [ebx + 8], 1234h
    mov dx, 3
    arpl word ptr [ebx + 8], dx
    arpl word ptr [ebx + 8], dx
    mov ax, TSS0                           ; LTR, then STR each way
    ltr ax
    mov eax, 0FFFFFFFFh
    str eax
    mov ax, 0FFFFh
    str ax
    str word ptr [ebx + 12]
    mov ax, TSS0
    lar ecx, eax                           ; (a busy TSS now)
    hlt

    align 8
gdt:
    dd 0, 0
    dd 0000FFFFh, 00CF9B00h                ; 08h: code, ring 0
    dd 0000FFFFh, 00CF9300h                ; 10h: data, ring 0
    dd 0000FFFFh, 00CFFB00h                ; 18h: code, ring 3
    dd 0000FFFFh, 00CFF300h                ; 20h: data, ring 3
    dd 30000067h, 00008900h                ; 28h: TSS at 3000h, limit 67h (available)
    dd 0000FFFFh, 00CF1300h                ; 30h: data, not present
    dd 00000FFFh, 00409110h                ; 38h: read-only data, base 100000h, limit FFFh bytes
    dd 0000FFFFh, 00CF9F00h                ; 40h: conforming code
    dd 0000FFFFh, 00CF9900h                ; 48h: execute-only code
    dd 0000FFFFh, 00CFD300h                ; 50h: data, ring 2
    dd 00080000h, 0000EC00h                ; 58h: a call gate
gdt_end:
    dd 0000FFFFh, 00CF9300h                ; (60h, past the limit: a data descriptor no probe may see)
gdt_pointer:
    dw gdt_end - gdt - 1
    dd gdt

TSS0 EQU 28h
