; tb/core/segments.asm: segment loads (M6b) against the model at every retirement, the selectors and the hidden
; parts compared (`make core_system`, 8 buses). A GDT whose descriptors start with their accessed bits clear (each
; first load takes the assist: the bit set by a locked write, the descriptor read again); MOV Sreg, r and m,
; POP Sreg, LDS, LES, LFS, LGS, LSS; loads, stores and strings through segments with a base, right after the
; load (they wait for it); MOV r/m, Sreg and PUSH Sreg read back at once; a null selector; SS changed under
; pushes and pops; a selector with RPL 3; a GDT not 4-aligned (each descriptor load takes the assist: its long form reads dwords).
_start:
    mov esp, 1FF0h
    lgdt fword ptr [gdt_pointer]
    mov word ptr [1000h + 10h], 1234h      ; what DATA1000:10h reads
    mov ax, DATA0
    mov ds, ax                             ; (the first load of DATA0: the assist)
    mov es, ax
    mov cx, DATA1000
    mov fs, cx                             ; base 1000h
    mov eax, fs:[10h]                      ; at once: waits for FS
    mov fs:[20h], eax
    mov bx, fs
    push fs
    pop gs                                 ; GS = FS
    mov edx, gs:[20h]
    mov word ptr [3000h], DATA1000
    mov es, word ptr [3000h]               ; MOV Sreg, m
    mov edi, 40h
    mov ecx, 4
    rep stosd                              ; into 1040h-104Fh, through ES's base
    mov ax, es
    mov [3004h], es                        ; MOV m, Sreg
    push es
    pop ecx
    xor eax, eax
    mov fs, ax                             ; a null selector
    mov ax, fs
    mov dword ptr [3010h], 200h            ; a far pointer: offset 200h, selector DATA1000
    mov word ptr [3014h], DATA1000
    lds esi, fword ptr [3010h]             ; DS's base 1000h now: DS:[esi] is 1200h
    mov dword ptr [esi], 0ABCDh
    mov eax, [esi]
    mov ax, DATA0
    mov ds, ax
    les edi, fword ptr [3010h]
    lfs ebp, fword ptr [3010h]
    lgs ebx, fword ptr [3010h]
    mov dword ptr [3020h], 1F00h           ; SS: STACK0, its first load, ESP 1F00h
    mov word ptr [3024h], STACK0
    lss esp, fword ptr [3020h]
    push 5
    push ds
    pop eax
    pop ebx
    mov ax, DATA0
    mov ss, ax                             ; SS again, then the stack through it at once
    push 7
    pop ecx
    mov ax, DATA1000                       ; a run of loads of one register
    mov gs, ax
    mov gs, ax
    mov gs, ax
    mov edx, gs:[10h]
    mov ax, DATA0                          ; ... between two bases: each read waits for the load before it
    mov cx, DATA1000
    mov gs, cx
    mov word ptr [6000h], ax               ; (6000h's line written back and dropped: read from the bus)
    wbinvd
    mov gs, cx
    mov gs, word ptr [6000h]               ; (the selector slow: the load before it commits first)
    mov edx, gs:[1010h]
    mov gs, cx
    mov edx, gs:[10h]
    mov gs, ax
    mov gs, cx
    mov edx, gs:[10h]
    mov ax, DATA3 + 3                      ; a selector with RPL 3 (its offset without it)
    mov fs, ax
    mov edx, fs:[1010h]
    mov ax, DATA0
    mov es, ax
    mov esi, OFFSET gdt                    ; the GDT copied to 5002h
    mov edi, 5002h
    mov ecx, (gdt_end - gdt) / 4
    rep movsd
    mov word ptr [3030h], gdt_end - gdt - 1
    mov dword ptr [3032h], 5002h
    lgdt fword ptr [3030h]
    mov ax, DATA1000
    mov fs, ax
    mov eax, fs:[10h]
    mov ax, DATA0
    mov ds, ax
    mov es, ax
    hlt

    align 8
gdt:
    dd 0, 0
    dd 0000FFFFh, 00CF9A00h                ; 08h: code, flat
    dd 0000FFFFh, 00CF9200h                ; 10h: data, flat (accessed clear)
    dd 1000FFFFh, 00409200h                ; 18h: data, base 1000h, limit FFFFh, bytes
    dd 0000FFFFh, 00CF9200h                ; 20h: the stack's, flat
    dd 0000FFFFh, 00CFF200h                ; 28h: data, flat, DPL 3
gdt_end:
gdt_pointer:
    dw gdt_end - gdt - 1
    dd gdt

DATA0    EQU 10h
DATA1000 EQU 18h
STACK0   EQU 20h
DATA3    EQU 28h
