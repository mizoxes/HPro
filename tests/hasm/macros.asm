; the macro layer's forms
CHECK   MACRO   cc, n
        LOCAL   ok
        j&cc    ok
        mov     eax, n
        hlt
ok:
        ENDM
SET_GATE MACRO  vector, target
        mov     eax, OFFSET target
        mov     word ptr [idt + vector * 8], ax
        shr     eax, 16
        mov     word ptr [idt + vector * 8 + 6], ax
        ENDM
CATCH   MACRO   label, vector, code, n
label:
        cmp     dword ptr [last_vector], vector
        CHECK   e, n
        IF      code + 1
        cmp     dword ptr [last_code], code
        CHECK   e, n
        ENDIF
        ENDM
BYTES   MACRO   list
        DB      list
        ENDM

start:  cmp     eax, 5
        CHECK   e, 3
        CHECK   ne, 4
        SET_GATE 13, handler
        CATCH   r1, 13, 0, 7
        CATCH   r2, 6, -1, 8
again:  CHECK   b, 9
k = 0
        REPT    4
        mov     edi, 10000h + k * 50h + (k MOD 3) * 5
        IF      k MOD 3 EQ 1
        nop
        ELSEIF  k MOD 3 EQ 2
        nop
        inc     edx
        ELSE
        cld
        ENDIF
k = k + 1
        ENDM
        BYTES   <1, 2, 3>
        mov     ecx, k
size = finish - start
        mov     ebx, size
handler: hlt
finish:
idt     DD      0
last_vector DD  0
last_code DD    0
