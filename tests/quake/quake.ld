/* quake.ld: the Quake port's layout: everything from address 0, the entry
 * first; the BSS after the data, dword aligned (qstart.S clears it), and
 * all of it below 3 MB, under the stack (sys_board.c's map). */
ENTRY(_start)
SECTIONS
{
    . = 0;
    .text : { *(.text.start) *(.text*) }
    .rodata : { *(.rodata*) }
    .data : { *(.data*) }
    .bss ALIGN(4) : {
        __bss_start = .;
        *(.bss*)
        *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    }
    ASSERT(__bss_end <= 0x00300000, "quake.ld: the program runs into its stack")
    /DISCARD/ : { *(.comment*) *(.note*) *(.eh_frame*) }
}
