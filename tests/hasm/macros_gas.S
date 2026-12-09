    .intel_syntax noprefix
    .code32
    .macro CHECK cc, n
    j\cc    1f
    mov     eax, \n
    hlt
1:
    .endm
    .macro SET_GATE vector, target
    mov     eax, offset \target
    mov     word ptr [idt + \vector * 8], ax
    shr     eax, 16
    mov     word ptr [idt + \vector * 8 + 6], ax
    .endm
    .macro CATCH label, vector, code, n
\label:
    cmp     dword ptr [last_vector], \vector
    CHECK   e, \n
    .if \code + 1
    cmp     dword ptr [last_code], \code
    CHECK   e, \n
    .endif
    .endm
start:  cmp     eax, 5
    CHECK   e, 3
    CHECK   ne, 4
    SET_GATE 13, handler
    CATCH   r1, 13, 0, 7
    CATCH   r2, 6, -1, 8
again:  CHECK   b, 9
    .irp k, 0, 1, 2, 3
    mov     edi, 0x10000 + \k * 0x50 + (\k % 3) * 5
    .if \k % 3 == 1
    nop
    .elseif \k % 3 == 2
    nop
    inc     edx
    .else
    cld
    .endif
    .endr
    .byte 1, 2, 3
    mov     ecx, 4
    mov     ebx, offset finish - start
handler: hlt
finish:
idt:    .long 0
last_vector: .long 0
last_code: .long 0
