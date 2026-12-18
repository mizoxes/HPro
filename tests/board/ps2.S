/* ps2.S: the Quake board's keyboard and mouse (HSoC's kbc.sv at ports E0h and 180h, HIC lines 5 and 7, each on
 * a PS/2 wire to rtl/chipset/ps2_device.sv) checked on the board's simulation (make board_ps2), the bench the
 * relay: once the core has had time to set both up, it pushes a key's press and release (A: 1C F0 1C) to the
 * keyboard and a mouse packet (the left button, 5 right, 5 down: 29 05 FB, Y's sign in bit 5) to the mouse. The program sets each controller's clock (150 bus clocks a microsecond) and its receive interrupt,
 * resets the keyboard (FF: FA AA), resets, identifies and enables the mouse (FF: FA AA 00; F2: FA 00; F4: FA),
 * each answer taken by interrupt into the device's ring, then waits by HLT for the pushed bytes. It passes by
 * printing "PS/2: ok" and writing frame 1 (the bench stops there); it fails by printing what went wrong and
 * halting. */
        .set    CODE, 0x08
        .set    DATA, 0x10
        .set    HIC_IMR, 0x28
        .set    HIC_EOI, 0x2C
        .set    KEYBOARD, 0xE0                  /* the controllers' ports: ID, DATA, STATUS, CTRL, TCLK */
        .set    MOUSE, 0x180
        .set    ID, 0x00
        .set    DATA_PORT, 0x04                 /* R: pop (bit 31 set when empty); W: send */
        .set    STATUS, 0x08
        .set    CTRL, 0x0C                      /* bit 0 enabled, 1 the receive interrupt */
        .set    TCLK, 0x10
        .set    CONSOLE, 0xB0
        .set    FRAME, 0xB4

        .section .text.start, "ax"
        .globl  _start
_start:
        lgdt    gdt_pointer
        ljmp    $CODE, $flat
flat:   movw    $DATA, %ax
        movw    %ax, %ds
        movw    %ax, %es
        movw    %ax, %ss
        movl    $0x80000, %esp
        /* the IDT: every vector a failure but 25h, the keyboard's, and 27h, the mouse's */
        xorl    %ecx, %ecx
1:      movl    $unexpected, %eax
        cmpl    $0x25, %ecx
        jne     2f
        movl    $keyboard_interrupt, %eax
2:      cmpl    $0x27, %ecx
        jne     3f
        movl    $mouse_interrupt, %eax
3:      orl     $CODE << 16, %eax
        movl    %eax, idt(, %ecx, 8)
        movl    $0x8E00, idt + 4(, %ecx, 8)
        incl    %ecx
        cmpl    $256, %ecx
        jne     1b
        lidt    idt_pointer

        /* both controllers: their IDs, 150 clocks a microsecond, enabled with the receive interrupt */
        movw    $KEYBOARD, %bx
        call    controller_start
        movw    $MOUSE, %bx
        call    controller_start
        movl    $0xFFFFFF5F, %eax               /* the HIC: lines 5 and 7 unmasked */
        outl    %eax, $HIC_IMR
        sti

        /* the keyboard reset: FA AA */
        movw    $KEYBOARD, %bx
        movl    $0xFF, %eax
        movl    $keyboard_ring, %esi
        movl    $2, %ecx
        call    command
        /* the mouse: reset FA AA 00, identify FA 00, enable FA */
        movw    $MOUSE, %bx
        movl    $0xFF, %eax
        movl    $mouse_ring, %esi
        movl    $3, %ecx
        call    command
        movl    $0xF2, %eax
        movl    $5, %ecx
        call    command
        movl    $0xF4, %eax
        movl    $6, %ecx
        call    command

        /* the bench's bytes: the key's three, the mouse's packet */
        movl    $keyboard_ring, %esi
        movl    $5, %ecx
        call    wait_for
        movl    $mouse_ring, %esi
        movl    $9, %ecx
        call    wait_for
        cli
        movl    $keyboard_expected, %esi
        movl    $keyboard_ring, %edi
        movl    $5, %ecx
        call    compare
        movl    $mouse_expected, %esi
        movl    $mouse_ring, %edi
        movl    $9, %ecx
        call    compare
        movl    $ok, %esi
        call    print
        movl    $1, %eax
        outl    %eax, $FRAME
        jmp     .

/* controller_start(BX = its first port): its ID checked, TCLK 150, CTRL enabled with the receive interrupt */
controller_start:
        movw    %bx, %dx
        inl     %dx, %eax
        cmpl    $0x0143424B, %eax               /* "KBC", version 1 */
        movl    $wrong_id, %esi
        jne     fail
        leal    TCLK(%ebx), %edx
        movl    $150, %eax
        outl    %eax, %dx
        leal    CTRL(%ebx), %edx
        movl    $3, %eax
        outl    %eax, %dx
        ret

/* command(BX = the controller, EAX = the byte, ESI = its ring, ECX = the ring's count once answered): sent, then
 * its answer waited for */
command:
        leal    DATA_PORT(%ebx), %edx
        outl    %eax, %dx
/* wait_for(ESI = a ring, ECX = a count): HLT until the interrupts have brought the ring to the count (checked with
 * interrupts off, then STI HLT: STI's one-instruction delay keeps an interrupt from coming between them) */
wait_for:
        cli
        cmpl    %ecx, (%esi)
        jae     1f
        sti
        hlt
        jmp     wait_for
1:      sti
        ret

/* compare(ESI = the bytes expected, EDI = the ring, ECX = how many) */
compare:
        xorl    %edx, %edx
1:      movb    (%esi, %edx), %al
        cmpb    %al, 4(%edi, %edx)
        jne     2f
        incl    %edx
        cmpl    %ecx, %edx
        jne     1b
        ret
2:      movl    $wrong_byte, %esi
        jmp     fail

/* the controllers' interrupts: every byte waiting popped into the ring (its count, then its bytes); the line
 * ended (EOI takes the line's number) */
keyboard_interrupt:
        pushal
        movw    $KEYBOARD + DATA_PORT, %dx
        movl    $keyboard_ring, %edi
        movl    $5, %ebx
        jmp     drain
mouse_interrupt:
        pushal
        movw    $MOUSE + DATA_PORT, %dx
        movl    $mouse_ring, %edi
        movl    $7, %ebx
drain:  inl     %dx, %eax
        testl   %eax, %eax
        js      1f                              /* (bit 31: empty) */
        movl    (%edi), %ecx
        cmpl    $28, %ecx
        jae     drain                           /* (a ring full: the byte dropped) */
        movb    %al, 4(%edi, %ecx)
        incl    (%edi)
        jmp     drain
1:      movl    %ebx, %eax
        outl    %eax, $HIC_EOI
        popal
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
        .balign 4
keyboard_ring:  .long 0
        .space  28
mouse_ring:     .long 0
        .space  28
keyboard_expected:  .byte 0xFA, 0xAA, 0x1C, 0xF0, 0x1C
mouse_expected:     .byte 0xFA, 0xAA, 0x00, 0xFA, 0x00, 0xFA, 0x29, 0x05, 0xFB
ok:             .asciz  "PS/2: ok\n"
wrong_id:       .asciz  "PS/2: a controller's ID wrong\n"
wrong_byte:     .asciz  "PS/2: a byte not the one expected\n"
wrong_vector:   .asciz  "an interrupt at a vector not a controller's\n"
        .bss
        .balign 8
idt:    .space  256 * 8
