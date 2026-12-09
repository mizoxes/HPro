; tf_steps.asm: single-stepping (TF set) through every kind of instruction boundary (step 3, stage C3). The
; #DB handler counts the traps and returns; the testbench compares the CPU with the model at every
; instruction, so each trap's place and return address is checked there. The kinds: relative jumps taken
; and not, CALL and RET, LOOP, JMP r and m, a far CALL into a conforming segment and its RETF, INT n (the
; trap after its delivery), a caught #DE (no trap for an instruction that faults; stepping goes on after
; the handler), x87 instructions (no early start while stepping), a push and a pop across a line, REP
; STOSD and REP CMPSB ending early, MOV SS and POP SS (their shadow), STI and CLI, PUSHF/POPF keeping TF.
; It ends with TF cleared by the handler at the stop label, and the count against the model's own.
        INCLUDE "testlib.inc"

tests:
        SET_GATE 1, db_handler
        SET_GATE 40h, int40_handler
        fninit
        mov     ebp, esp
        pushfd
        or      dword ptr [esp], 100h
        popfd
        mov     eax, 5
        jmp     @F
        nop
@@:     cmp     eax, 5
        jne     @F                              ; not taken
        je      @F                              ; taken
        nop
@@:     call    sub_near
        mov     ecx, 3
@@:     add     eax, ecx
        loop    @B
        mov     esi, OFFSET @F
        jmp     esi
        nop
@@:     jmp     dword ptr [jump_pointer]
after_indirect_jump:
        call    CONF0:sub_far
        int     40h
        xor     edx, edx
        xor     ecx, ecx
        TRY     c1
        div     ecx                             ; #DE under TF: the fault, no trap
        CATCH   c1, 0, -1, 1
        fld1
        fadd    st, st(0)
        fsqrt
        fstp    qword ptr [fp_result]
        mov     esp, STACK0_TOP - 10h - 2       ; a push and a pop across a line
        push    eax
        pop     ebx
        mov     esp, ebp
        cld
        mov     edi, OFFSET string_a
        mov     ecx, 4
        rep     stosd
        mov     esi, OFFSET string_a
        mov     edi, OFFSET string_b
        mov     ecx, 8
        repe    cmpsb                           ; ends early: string_b differs at its third byte
        mov     ax, ss
        mov     ss, ax                          ; no trap behind it
        push    ss
        pop     ss                              ; nor behind POP SS
        sti
        cli
        pushfd                                  ; TF in the image
        pop     edx
        push    edx
        popfd                                   ; TF kept
        nop
tf_stop:
        mov     eax, [db_count]
        cmp     eax, 20
        CHECK   a, 2                            ; (the exact count is the model's, compared by the testbench)
        PASS

sub_near:
        inc     eax
        ret
sub_far:
        inc     eax
        retf
int40_handler:
        inc     eax
        iretd
db_handler:
        inc     dword ptr ss:[db_count]
        cmp     dword ptr [esp], OFFSET tf_stop
        jne     @F
        and     dword ptr [esp + 8], NOT 100h
@@:     iretd

        .DATA
jump_pointer DD      after_indirect_jump
db_count    DD      0
fp_result   DD      0, 0
string_a    DB      16 DUP (0)
string_b    DB      5, 0, 9, 0, 5, 0, 0, 0
        .CODE
