/* native.S: runs one test sequence natively (32-bit): the registers and
 * EFLAGS from `native_in` and the x87's state from `native_fpu_in`, the code
 * at `native_code`, which ends with a jump to native_back; the registers
 * and EFLAGS to `native_out`, the x87's state to `native_fpu_out`. The
 * host's own x87 state is kept aside meanwhile. */
    .text
    .globl run_native
run_native:
    pushal
    pushfl
    fnsave host_fpu
    frstor native_fpu_in
    movl %esp, saved_esp
    pushl native_in + 32          /* EFLAGS */
    popfl
    movl native_in + 0,  %eax
    movl native_in + 4,  %ecx
    movl native_in + 8,  %edx
    movl native_in + 12, %ebx
    movl native_in + 20, %ebp
    movl native_in + 24, %esi
    movl native_in + 28, %edi
    movl native_in + 16, %esp
    jmp *native_code
    .globl native_back
native_back:
    movl %eax, native_out + 0
    movl %ecx, native_out + 4
    movl %edx, native_out + 8
    movl %ebx, native_out + 12
    movl %esp, native_out + 16
    movl %ebp, native_out + 20
    movl %esi, native_out + 24
    movl %edi, native_out + 28
    movl saved_esp, %esp
    pushfl
    popl native_out + 32
    fnsave native_fpu_out
    frstor host_fpu
    popfl
    popal
    ret
    .data
saved_esp: .long 0
host_fpu:  .space 108
    .section .note.GNU-stack,"",@progbits
