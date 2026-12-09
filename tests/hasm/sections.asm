; sections.asm: .CODE and .DATA (each with its own address), ALIGN in data, IFDEF / IFNDEF; its GNU as twin
; is sections_gas.S (linked with the data at 10000h)
FLAT = 1
start:  mov     eax, [counter]
        .DATA
        ORG     10000h
counter DD      5
        DB      1
        ALIGN   4
table   DD      start, later
        .CODE
        IFDEF   FLAT
        inc     eax
        ENDIF
        IFNDEF  FLAT
        dec     eax
        ENDIF
        IFDEF   later
        cld
        ENDIF
        IFDEF   start
        nop
        ENDIF
later:  mov     [table], eax
        .DATA
more    DW      7
        .CODE
        hlt
