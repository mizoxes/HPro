; tf_shadow.asm: the single-step trap (step 3, stage C3), checked against PRM 9.3.4 and 11.3.1.4. A #DB
; handler logs each trap's return EIP; the sequence runs with TF set, and the log must be, in order:
; - none after the POPF that sets TF; one after the next instruction;
; - none after MOV SS (its shadow holds off the trap), one after the instruction behind it;
; - one after LSS (LSS makes no shadow);
; - one after each element of a REP MOVSB (the manuals say nothing; the model's reading): the REP's own
; EIP until the last element;
; - after INT n: the handler's first instruction (INT clears TF; the trap comes after its delivery), none
; inside the handler, and one after each instruction once its IRET is back.
; The handler clears TF at the stop label. Then the log is compared with the table.
        INCLUDE "testlib.inc"

tests:
        SET_GATE 1, db_handler
        SET_GATE 40h, int40_handler
        mov     dword ptr [db_count], 0
        mov     [ss_pointer], esp
        mov     word ptr [ss_pointer + 4], DATA0
        pushfd
        or      dword ptr [esp], 100h
        popfd                                   ; TF set: no trap after the POPF
t_a:    nop                                     ; a trap: EIP t_b
t_b:    mov     ax, ss                          ; t_c
t_c:    mov     ss, ax                          ; none: MOV SS's shadow
t_d:    nop                                     ; t_e
t_e:    lss     esp, [ss_pointer]               ; t_f: LSS makes no shadow
t_f:    mov     ecx, 3                          ; t_f2
t_f2:   mov     esi, OFFSET source              ; t_f3
t_f3:   mov     edi, OFFSET target              ; t_g
t_g:    rep     movsb                           ; t_g, t_g (ECX 2, 1), then t_h after the last element
t_h:    int     40h                             ; int40_handler (none inside it: TF cleared)
t_i:    nop                                     ; t_j
t_j:    nop                                     ; tf_end: the handler clears TF
tf_end:
        cmp     dword ptr [db_count], 13
        CHECK   e, 1
        mov     ecx, 0
@@:     mov     eax, [db_log + ecx * 4]
        cmp     eax, [expected + ecx * 4]
        jne     @F
        inc     ecx
        cmp     ecx, 13
        jne     @B
        PASS
@@:     lea     eax, [ecx + 10]                 ; check 10 + the first entry that differs
        jmp     lib_fail

db_handler:                                     ; a trap: the frame is EIP, CS, EFLAGS (no error code)
        push    eax
        push    ebx
        mov     ebx, ss:[db_count]
        mov     eax, [esp + 8]
        mov     ss:[db_log + ebx * 4], eax
        inc     dword ptr ss:[db_count]
        cmp     eax, OFFSET tf_end
        jne     @F
        and     dword ptr [esp + 16], NOT 100h  ; TF off in the pushed EFLAGS
@@:     pop     ebx
        pop     eax
        iretd
int40_handler:
        iretd

        .DATA
expected:
        DD      t_b, t_c, t_e, t_f, t_f2, t_f3, t_g, t_g, t_g, t_h, int40_handler, t_j, tf_end
db_count    DD      0
db_log      DB      4 * 32 DUP (0)
ss_pointer  DD      0, 0
source      DB      1, 2, 3, 4
target      DB      4 DUP (0)
        .CODE
