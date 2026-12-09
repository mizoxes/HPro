    .intel_syntax noprefix
    .code32
start:  push    offset start
    push    offset here
    push    5
here:   add     eax, offset here
    add     eax, 12
    mov     ecx, [ebx + here]
    mov     ecx, [ebx + 12]
    imul    edx, ecx, offset here
    imul    edx, ecx, 7
    cmp     dword ptr [esi], offset start + 4
    mov     eax, [eax*1 + 0x1138]
    mov     eax, [ecx*1]
    mov     eax, [eax*1 + ebx]
    mov     eax, [ebx + eax*1 + 4]
    mov     eax, [ebx + ecx]
    lea     eax, [ecx*1 + 0]
    hlt
