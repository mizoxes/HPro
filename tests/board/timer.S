/* timer.S: the Quake board's HIT and HIC (rtl/chipset, ports 40h and 20h: rtl/bringup/quake_board.sv) checked
 * on the board's simulation (make board_timer). It reads both IDs, then runs the HIT's channel 0 every 100
 * ticks of 1 us, its interrupt through the HIC's line 0 at vector 20h, and waits by HLT for five of them. The
 * handler clears the channel's STATUS, ends the line with EOI, and takes RDTSC at the first and the fifth: four
 * periods, 400 us, are 60000 clocks at the board's 150 MHz. It passes by printing "HIT and HIC: ok" and
 * writing frame 1 (the bench stops there); it fails by printing what went wrong and halting. */
        .set    CODE, 0x08
        .set    DATA, 0x10
        .set    HIC_IMR, 0x28
        .set    HIC_EOI, 0x2C
        .set    HIC_ID, 0x3C
        .set    HIT_DIV, 0x40
        .set    HIT_STATUS, 0x44
        .set    HIT_ID, 0x48
        .set    HIT_CTRL0, 0x50                 /* bit 0 enable, 1 one-shot, 2 interrupt enable */
        .set    HIT_RELOAD0, 0x54
        .set    CONSOLE, 0xB0
        .set    FRAME, 0xB4
        .set    PERIODS_CLOCKS, 60000           /* four periods of 100 us at 150 MHz */
        .set    SLACK, 1000                     /* the RDTSC's distance from each interrupt varies by this */

        .section .text.start, "ax"
        .globl  _start
_start:
        lgdt    gdt_pointer                     /* the gates need a code selector: a flat GDT */
        ljmp    $CODE, $flat
flat:   movw    $DATA, %ax
        movw    %ax, %ds
        movw    %ax, %es
        movw    %ax, %ss
        movl    $0x80000, %esp
        /* the IDT: every vector a failure but 20h, the timer's (the handlers below 64K: a gate's high half 8E00h,
         * present, ring 0, a 32-bit interrupt gate) */
        xorl    %ecx, %ecx
1:      movl    $unexpected, %eax
        cmpl    $0x20, %ecx
        jne     2f
        movl    $tick, %eax
2:      orl     $CODE << 16, %eax
        movl    %eax, idt(, %ecx, 8)
        movl    $0x8E00, idt + 4(, %ecx, 8)
        incl    %ecx
        cmpl    $256, %ecx
        jne     1b
        lidt    idt_pointer

        inl     $HIC_ID, %eax
        cmpl    $0x01434948, %eax               /* "HIC", version 1 */
        movl    $wrong_hic_id, %esi
        jne     fail
        inl     $HIT_ID, %eax
        cmpl    $0x02544948, %eax               /* "HIT", version 2 */
        movl    $wrong_hit_id, %esi
        jne     fail

        movl    $0xFFFFFFFE, %eax               /* the HIC: line 0 unmasked (its vector base 20h, reset's) */
        outl    %eax, $HIC_IMR
        xorl    %eax, %eax                      /* the HIT: a tick each reference period (1 us) */
        outl    %eax, $HIT_DIV
        movl    $100, %eax
        outl    %eax, $HIT_RELOAD0
        movl    $5, %eax                        /* channel 0 periodic, its interrupt enabled */
        outl    %eax, $HIT_CTRL0
        sti
3:      hlt
        cmpl    $5, ticks
        jb      3b
        cli

        movl    last, %eax
        subl    first, %eax
        subl    $PERIODS_CLOCKS - SLACK, %eax
        cmpl    $2 * SLACK, %eax
        movl    $wrong_period, %esi
        ja      fail
        movl    $ok, %esi
        call    print
        movl    $1, %eax
        outl    %eax, $FRAME
        jmp     .

/* the timer's interrupt: channel 0's STATUS cleared (its level dropped), line 0 ended, counted */
tick:   pushl   %eax
        pushl   %edx
        movl    $1, %eax
        outl    %eax, $HIT_STATUS
        xorl    %eax, %eax
        outl    %eax, $HIC_EOI
        rdtsc
        incl    ticks
        cmpl    $1, ticks
        jne     1f
        movl    %eax, first
1:      movl    %eax, last
        popl    %edx
        popl    %eax
        iret

unexpected:
        movl    $wrong_vector, %esi
fail:   call    print
        cli
        hlt

/* print(ESI): the string at ESI onto the board's console */
print:  lodsb
        testb   %al, %al
        jz      1f
        outb    %al, $CONSOLE
        jmp     print
1:      ret

        .data
        .balign 8
gdt:    .quad   0
        .quad   0x00CF9A000000FFFF              /* CODE: flat, 32-bit, ring 0 */
        .quad   0x00CF92000000FFFF              /* DATA */
gdt_pointer:
        .word   3 * 8 - 1
        .long   gdt
idt_pointer:
        .word   256 * 8 - 1
        .long   idt
ticks:  .long   0
first:  .long   0
last:   .long   0
ok:     .asciz  "HIT and HIC: ok\n"
wrong_hic_id:   .asciz  "HIC: its ID wrong\n"
wrong_hit_id:   .asciz  "HIT: its ID wrong\n"
wrong_period:   .asciz  "HIT: four periods not 60000 clocks\n"
wrong_vector:   .asciz  "an interrupt at a vector not the timer's\n"
        .bss
        .balign 8
idt:    .space  256 * 8
