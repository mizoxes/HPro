    .intel_syntax noprefix
    .code32
    .text
start:  mov     eax, [counter]
    .data
counter: .long 5
    .byte 1
    .balign 4
table:  .long start, later
    .text
    inc     eax
    nop
later:  mov     [table], eax
    .data
more:   .word 7
    .text
    hlt
