/* nic.S: the Quake board's network controller (rtl/chipset/nic.sv, ports 160h, packet memory F0000000h)
 * checked on the board's simulation (make board_nic), whose bench plays the relay: it reports the link up and
 * the board's MAC address, and gives each frame the core sends back to it, every byte inverted. The program
 * reads the ID, the link and the address, sends FRAMES frames of odd lengths into the transmit ring, and waits
 * by HLT for their echoes, each received by the interrupt (HIC line 6, vector 26h), whose handler checks each
 * against what was sent and moves the receive ring's head on. Then STATUS must say a frame was sent, and clear.
 * First it writes SCAN_WORD to the VRAM's first word, which the bench, as the relay streaming the display, must
 * read through the host window while the core runs.
 * It passes by printing "NIC: ok" and writing frame 1 (the bench stops there); it fails by printing what went
 * wrong and halting. */
        .set    CODE, 0x08
        .set    DATA, 0x10
        .set    HIC_IMR, 0x28
        .set    HIC_EOI, 0x2C
        .set    NIC_ID, 0x160
        .set    NIC_CTRL, 0x164
        .set    NIC_STATUS, 0x168               /* 0 received, 1 sent (write 1 to clear), 2 the link up */
        .set    NIC_TX, 0x16C                   /* 4:0 our tail, 20:16 the relay's head */
        .set    NIC_RX, 0x170                   /* 4:0 our head, 20:16 the relay's tail */
        .set    NIC_MAC_LOW, 0x174
        .set    TRANSMIT_SLOTS, 0xF0000000      /* 16 of 2 KB: the length, then the frame */
        .set    RECEIVE_SLOTS, 0xF0008000
        .set    CONSOLE, 0xB0
        .set    FRAME, 0xB4
        .set    FRAMES, 3
        .set    VRAM, 0xE0000000
        .set    SCAN_WORD, 0x4E494321           /* (tb/quake_board/tb.cpp's) */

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
        movl    $SCAN_WORD, VRAM
        /* the IDT: every vector a failure but 26h, the NIC's */
        xorl    %ecx, %ecx
1:      movl    $unexpected, %eax
        cmpl    $0x26, %ecx
        jne     2f
        movl    $received, %eax
2:      orl     $CODE << 16, %eax
        movl    %eax, idt(, %ecx, 8)
        movl    $0x8E00, idt + 4(, %ecx, 8)
        incl    %ecx
        cmpl    $256, %ecx
        jne     1b
        lidt    idt_pointer

        movw    $NIC_ID, %dx
        inl     %dx, %eax
        cmpl    $0x0143494E, %eax               /* "NIC", version 1 */
        movl    $wrong_id, %esi
        jne     fail
        movw    $NIC_STATUS, %dx
        inl     %dx, %eax
        testl   $4, %eax
        movl    $no_link, %esi
        jz      fail
        movw    $NIC_MAC_LOW, %dx
        inl     %dx, %eax
        cmpl    $0x52504802, %eax               /* 02:48:50:52 (the bench's, as relay.c's) */
        movl    $wrong_mac, %esi
        jne     fail

        movl    $0xFFFFFFBF, %eax               /* the HIC: line 6 unmasked (vector 20h + 6) */
        outl    %eax, $HIC_IMR
        movw    $NIC_CTRL, %dx                  /* an interrupt on each received frame */
        movl    $1, %eax
        outl    %eax, %dx

        /* the frames: frame k's length 61 + 100 k, its byte i (k * 31 + i) mod 256, into transmit slot k */
        xorl    %ebx, %ebx
3:      movl    %ebx, %eax
        call    frame_length
        movl    %ebx, %edi
        shll    $11, %edi
        addl    $TRANSMIT_SLOTS, %edi
        movl    %eax, (%edi)
        addl    $4, %edi
        movl    %eax, %ecx
        xorl    %edx, %edx
4:      movl    %ebx, %eax
        imull   $31, %eax
        addl    %edx, %eax
        stosb
        incl    %edx
        loop    4b
        incl    %ebx
        movw    $NIC_TX, %dx                    /* our tail past it: the relay's to send */
        movl    %ebx, %eax
        outl    %eax, %dx
        cmpl    $FRAMES, %ebx
        jne     3b

        sti
5:      hlt
        cmpl    $FRAMES, echoes
        jb      5b
        cli

        movw    $NIC_STATUS, %dx                /* sent, then cleared */
        inl     %dx, %eax
        testl   $2, %eax
        movl    $not_sent, %esi
        jz      fail
        movl    $2, %eax
        outl    %eax, %dx
        inl     %dx, %eax
        testl   $2, %eax
        movl    $not_cleared, %esi
        jnz     fail
        movl    $ok, %esi
        call    print
        movl    $1, %eax
        outl    %eax, $FRAME
        jmp     .

/* frame_length(EAX = k): 61 + 100 k, in EAX */
frame_length:
        imull   $100, %eax
        addl    $61, %eax
        ret

/* the NIC's interrupt: each waiting frame checked against the one sent (every byte inverted), its slot given
 * back; the line ended */
received:
        pushal
6:      movw    $NIC_RX, %dx
        inl     %dx, %eax
        movl    %eax, %ebx
        shrl    $16, %ebx
        andl    $31, %ebx                       /* the relay's tail */
        andl    $31, %eax                       /* our head */
        cmpl    %eax, %ebx
        je      8f
        movl    %eax, %esi
        andl    $15, %esi
        shll    $11, %esi
        addl    $RECEIVE_SLOTS, %esi            /* the slot */
        movl    echoes, %eax
        call    frame_length
        cmpl    %eax, (%esi)
        movl    $wrong_length, %esi
        jne     fail
        movl    %eax, %ecx
        movl    echoes, %esi
        shll    $11, %esi
        addl    $RECEIVE_SLOTS + 4, %esi
        xorl    %edx, %edx
7:      movl    echoes, %eax
        imull   $31, %eax
        addl    %edx, %eax
        notl    %eax
        cmpb    %al, (%esi, %edx)
        jne     wrong_byte
        incl    %edx
        loop    7b
        incl    echoes
        movw    $NIC_RX, %dx                    /* our head past it */
        movl    echoes, %eax
        outl    %eax, %dx
        jmp     6b
8:      xorl    %eax, %eax
        outl    %eax, $HIC_EOI
        popal
        iret
wrong_byte:
        movl    $wrong_echo, %esi
        jmp     fail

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
echoes: .long   0
ok:             .asciz  "NIC: ok\n"
wrong_id:       .asciz  "NIC: its ID wrong\n"
no_link:        .asciz  "NIC: the link not up\n"
wrong_mac:      .asciz  "NIC: its MAC address wrong\n"
wrong_length:   .asciz  "NIC: an echo's length wrong\n"
wrong_echo:     .asciz  "NIC: an echo's byte wrong\n"
not_sent:       .asciz  "NIC: STATUS not saying a frame was sent\n"
not_cleared:    .asciz  "NIC: STATUS's sent bit not cleared\n"
wrong_vector:   .asciz  "an interrupt at a vector not the NIC's\n"
        .bss
        .balign 8
idt:    .space  256 * 8
