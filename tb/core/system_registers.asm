; tb/core/system_registers.asm: the system registers (M6a: renamed, hpro_pkg's CR0 to IDT_LIMIT) against the
; model at every retirement (`make core_system`, 8 buses). CR0 written with every bit but PG (no page tables:
; M6e) and read back as the model keeps it, then cleared; CR2 and CR3 written and read; CLTS; LGDT and LIDT
; read back by SGDT and SIDT, one of them across a line.
_start:
    mov esp, 1FF0h
    mov eax, cr0
    or eax, 7FFFFFFFh
    mov cr0, eax
    mov ebx, cr0
    and eax, 7FFFFFF0h
    mov cr0, eax
    mov cr2, eax
    mov ecx, cr2
    mov eax, 12345678h
    mov cr3, eax
    mov edx, cr3
    mov eax, cr0
    or eax, 8                              ; TS, then CLTS
    mov cr0, eax
    clts
    mov esi, cr0
    mov dword ptr [1000h], 00330017h
    mov dword ptr [1004h], 00004455h
    lgdt fword ptr [1000h]
    sgdt fword ptr [1010h]
    mov eax, [1010h]
    mov ebx, [1014h]
    lidt fword ptr [1002h]
    sidt fword ptr [103Dh]                 ; the limit's word and the base's dword across a line
    mov ecx, [103Dh]
    mov edx, [1041h]
    hlt
