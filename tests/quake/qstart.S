/* qstart.S: the Quake port's entry and setjmp/longjmp (the port written
 * for hcpu). The board starts the program at 0 in flat 32-bit
 * protected mode; the stack is set below 4 MB (Quake's hunk starts
 * there: sys_board.c), the BSS cleared, the x87 put in its FNINIT state,
 * and main called; it never returns (Sys_Quit halts). */
        .section .text.start, "ax"
        .globl  _start
_start:
        movl    $0x00400000, %esp
        movl    $__bss_start, %edi
        movl    $__bss_end, %ecx
        subl    %edi, %ecx
        shrl    $2, %ecx                /* (the BSS is dword aligned: quake.ld) */
        xorl    %eax, %eax
        cld
        rep stosl
        fninit
        call    main
1:      cli
        hlt
        jmp     1b

/* setjmp(environment): EBX, ESI, EDI, EBP, the caller's ESP and the
 * return address; 0. longjmp(environment, value): back to that setjmp's
 * return with value (1 if 0). */
        .text
        .globl  setjmp
setjmp:
        movl    4(%esp), %eax
        movl    %ebx, 0(%eax)
        movl    %esi, 4(%eax)
        movl    %edi, 8(%eax)
        movl    %ebp, 12(%eax)
        leal    4(%esp), %ecx
        movl    %ecx, 16(%eax)
        movl    (%esp), %ecx
        movl    %ecx, 20(%eax)
        xorl    %eax, %eax
        ret

        .globl  longjmp
longjmp:
        movl    4(%esp), %edx
        movl    8(%esp), %eax
        testl   %eax, %eax
        jnz     1f
        incl    %eax
1:      movl    0(%edx), %ebx
        movl    4(%edx), %esi
        movl    8(%edx), %edi
        movl    12(%edx), %ebp
        movl    16(%edx), %esp
        jmp     *20(%edx)
