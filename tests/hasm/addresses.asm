; addresses.asm: an operand that is an address takes its full-size form whatever its value; a number (also
; the difference of two labels) takes the shortest; a register written with a scale is the index. Its GNU as
; twin is addresses_gas.S.
start:  push    OFFSET start            ; an address at 0: a 32-bit immediate
        push    OFFSET here
        push    5                       ; a number: 8 bits
here:   add     eax, OFFSET here
        add     eax, 12
        mov     ecx, [ebx + here]       ; a 32-bit displacement
        mov     ecx, [ebx + 12]
        imul    edx, ecx, OFFSET here
        imul    edx, ecx, 7
        cmp     dword ptr [esi], OFFSET start + 4
        mov     eax, [eax*1 + 1138h]    ; the index, no base
        mov     eax, [ecx*1]
        mov     eax, [eax*1 + ebx]
        mov     eax, [ebx + eax*1 + 4]
        mov     eax, [ebx + ecx]
        lea     eax, [ecx*1 + 0]
        hlt
