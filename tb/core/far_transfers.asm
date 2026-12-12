; tb/core/far_transfers.asm: far JMP, CALL and RETF (M6b3) against the model at every retirement, CS's selector
; and hidden part compared (`make core_system`, 8 buses). Far transfers among flat code segments (followed as
; near ones are: no refetch), immediate and through memory, RETF and RETF n, a conforming segment; and a code
; segment whose base, 1003h, is not 16-aligned: into it and out of it (each refetches, at the target moved to the
; new base), with near branches, a loop, a near call and an indirect jump run inside it, x87 pointers stored there
; (FIP its EIP, FCS its selector, FDS a data segment's), and a far call from it returning to it. A selector with
; RPL 3 into the conforming segment (CS takes the CPL's); 66h's far JMP, CALL and RETF (16-bit offsets); a 66h
; relative jump (its EIP target wrapped at 64 KB) in code copied to 12000h, run in a segment based at 10000h.
_start:
    mov esp, 1FF0h
    lgdt fword ptr [gdt_pointer]
    jmp CODE0:flat                         ; (the first load of CODE0: the assist sets its accessed bit)
flat:
    mov ebx, 3000h
    call CODE0:far_routine
    call CONF0:far_routine
    mov dword ptr [ebx], OFFSET far_routine
    mov word ptr [ebx + 4], CODE0
    call fword ptr [ebx]
    mov dword ptr [ebx + 8], OFFSET conforming
    mov word ptr [ebx + 12], CONF0 + 3      ; (RPL 3: CS takes RPL 0, the CPL)
    jmp fword ptr [ebx + 8]
conforming:
    push 11h
    push 22h
    call CODE0:far_arguments               ; RETF 8
    mov dword ptr [ebx], OFFSET in_based - BASE
    mov word ptr [ebx + 4], BASED
    mov eax, 1000
    xor edx, edx
    mov ecx, 7
    div ecx                                ; (retirement held: the jump runs well before it retires)
    jmp fword ptr [ebx]                    ; into the based segment

in_based:                                  ; (run at EIP = its address - BASE)
    call based_near                        ; (first: its pushed EIP worked out as it is decoded)
    mov ecx, 5
    xor eax, eax
based_loop:
    add eax, ecx
    loop based_loop
    call based_near
    mov edx, OFFSET based_after - BASE
    jmp edx
    hlt
based_after:
    mov [ebx + 16], eax
    mov ax, DATA0
    mov ds, ax
    fninit
    fild dword ptr [ebx + 16]              ; FIP this EIP, FCS BASED, FDS DATA0
    fnstenv [ebx + 32]
    mov ax, DATA1
    mov es, ax
    fild dword ptr es:[ebx + 16]           ; FDS DATA1
    fnstenv es:[ebx + 64]
    call CODE0:far_routine                 ; out and back: RETF to the based segment
    call based_near
    mov [ebx + 20], esi
    jmp CODE0:back
based_near:
    inc esi
    ret

back:
    mov ax, cs
    mov [ebx + 24], eax
    db 66h, 0EAh                           ; JMP ptr16:16
    dw OFFSET back16
    dw CODE0
    hlt
back16:
    db 66h, 9Ah                            ; CALL ptr16:16, its RETF a word's
    dw OFFSET far_routine16
    dw CONF0
    mov dword ptr [12000h], 0CC01EB66h     ; 66h JMP short +1 (over an INT3), then RETF
    mov byte ptr [12004h], 0CBh
    call HIGH64K:2000h
    hlt

far_routine:
    inc edi
    retf
far_routine16:
    inc edi
    db 66h, 0CBh                           ; RETF (16-bit: IP and CS popped as words)
far_arguments:
    mov eax, [esp + 8]
    add eax, [esp + 12]
    retf 8

    align 8
gdt:
    dd 0, 0
    dd 0000FFFFh, 00CF9A00h                ; 08h: code, flat (accessed clear)
    dd 0000FFFFh, 00CF9200h                ; 10h: data, flat
    dd 0000FFFFh, 00CF9E00h                ; 18h: code, flat, conforming
    dd 1003FFFFh, 00CF9B00h                ; 20h: code, base 1003h (accessed: no assist)
    dd 0000FFFFh, 00CF9200h                ; 28h: data, flat
    dd 0000FFFFh, 00CF9B01h                ; 30h: code, base 10000h
gdt_end:
gdt_pointer:
    dw gdt_end - gdt - 1
    dd gdt

CODE0 EQU 08h
DATA0 EQU 10h
DATA1 EQU 28h
CONF0 EQU 18h
BASED EQU 20h
HIGH64K EQU 30h
BASE  EQU 1003h
