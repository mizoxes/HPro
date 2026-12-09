/* setjmp.h: EBX, ESI, EDI, EBP, ESP and the return address (qlibc_asm.S) */
#ifndef QUAKE_SETJMP_H
#define QUAKE_SETJMP_H
typedef unsigned long jmp_buf[6];
int setjmp(jmp_buf environment);
void longjmp(jmp_buf environment, int value) __attribute__((noreturn));
#endif
