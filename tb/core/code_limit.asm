; tb/core/code_limit.asm: M6c2c's check of CS's limit against the model at every retirement (`make core_system`,
; 8 buses), through HSoC's testlib. The code runs in CODE1M (base 0, so its offsets are the flat ones), its limit
; set below 64 K per case (set_limit); each case jumps to a probe past the test's code, whose fault resumes at the
; armed label below the limit. The model fetches an instruction's bytes as it goes, and faults at the first byte
; past the limit, #GP(0) at the instruction's address: an instruction across the limit, one that ends at it (the
; next faults), a jump's target past it; one that reads memory before it fetches its immediate (the ALU group's,
; IMUL's, a shift's, TEST's: the memory's fault first, but for a displacement across the limit; nothing written
; when the immediate is past it; a locked one's read never made); #UD against the limit (UD2, an unknown opcode
; with no ModRM fetched, BT's group's /0 with its imm8 never fetched, LEA's register form, 67h, an unknown
; opcode after 66h, and after two prefixes, one passed on); far JMPs (to a target past the limit; one that loads
; a lower limit, its target just past it, three times: the later ones predicted, and after a DIV, so that its
; selector's move and its target retire in one clock; one into a flat CS, its target past the old limit); REP
; STOSB across it (nothing stored); INT n to a handler past its CS's limit, IRET to an EIP past it; and a limit
; of 4 G, which an instruction wraps across (the model's EIP wraps).
        INCLUDE "testlib.inc"
tests:
        mov ax, STACK0LIM                      ; (SS: a stack segment past whose limit ss:[90000h] lies)
        mov ss, ax
        ; an instruction across the limit; one that ends at it (the next faults); a jump's target past it
        mov eax, OFFSET p_across + 3
        call set_limit
        xor eax, eax
        TRY a0
        jmp p_across
        CATCH a0, 13, 0, 1
        cmp dword ptr [last_eip], OFFSET p_across
        CHECK e, 2
        test eax, eax
        CHECK e, 3
        mov eax, OFFSET p_across + 4
        call set_limit
        xor eax, eax
        TRY a1
        jmp p_across
        CATCH a1, 13, 0, 4
        cmp dword ptr [last_eip], OFFSET p_across + 5
        CHECK e, 5
        cmp eax, 12345678h
        CHECK e, 6
        mov eax, OFFSET p_across - 1
        call set_limit
        TRY a2
        jmp p_across
        CATCH a2, 13, 0, 7
        cmp dword ptr [last_eip], OFFSET p_across
        CHECK e, 8
        ; a memory operand read before the immediate's fetch: its #SS first; a displacement across the limit first
        mov eax, OFFSET p_add + 7
        call set_limit
        TRY m0
        jmp p_add
        CATCH m0, 12, 0, 9
        mov eax, OFFSET p_add + 4
        call set_limit
        TRY m1
        jmp p_add
        CATCH m1, 13, 0, 10
        mov eax, OFFSET p_imul + 7
        call set_limit
        TRY m2
        jmp p_imul
        CATCH m2, 12, 0, 11
        mov eax, OFFSET p_shift + 6
        call set_limit
        TRY m3
        jmp p_shift
        CATCH m3, 12, 0, 12
        mov eax, OFFSET p_test + 6
        call set_limit
        TRY m4
        jmp p_test
        CATCH m4, 12, 0, 13
        mov eax, OFFSET p_test_byte + 6
        call set_limit
        TRY m5
        jmp p_test_byte
        CATCH m5, 12, 0, 14
        ; ... read, its immediate past the limit: nothing written; all of it within: written, the next faults
        mov dword ptr [d_word], 5
        mov eax, OFFSET p_write + 7
        call set_limit
        TRY m6
        jmp p_write
        CATCH m6, 13, 0, 15
        cmp dword ptr [last_eip], OFFSET p_write
        CHECK e, 16
        cmp dword ptr [d_word], 5
        CHECK e, 17
        mov eax, OFFSET p_locked + 3               ; a locked RMW's head across the limit: its locked read never
        call set_limit                             ; made
        TRY m8
        jmp p_locked
        CATCH m8, 13, 0, 47
        cmp dword ptr [d_word], 5
        CHECK e, 48
        mov eax, OFFSET p_write + 9
        call set_limit
        TRY m7
        jmp p_write
        CATCH m7, 13, 0, 18
        cmp dword ptr [last_eip], OFFSET p_write + 10
        CHECK e, 19
        cmp dword ptr [d_word], 5 + 12345678h
        CHECK e, 20
        ; #UD against the limit
        mov eax, OFFSET p_ud2 + 1
        call set_limit
        TRY u0
        jmp p_ud2
        CATCH u0, 6, -1, 21
        mov eax, OFFSET p_ud2
        call set_limit
        TRY u1
        jmp p_ud2
        CATCH u1, 13, 0, 22
        mov eax, OFFSET p_bound
        call set_limit
        TRY u2
        jmp p_bound
        CATCH u2, 6, -1, 23
        mov eax, OFFSET p_bt + 2
        call set_limit
        TRY u3
        jmp p_bt
        CATCH u3, 6, -1, 24
        mov eax, OFFSET p_bt_memory + 3
        call set_limit
        TRY u4
        jmp p_bt_memory
        CATCH u4, 13, 0, 25
        mov eax, OFFSET p_lea + 1
        call set_limit
        TRY u5
        jmp p_lea
        CATCH u5, 6, -1, 26
        mov eax, OFFSET p_lea
        call set_limit
        TRY u6
        jmp p_lea
        CATCH u6, 13, 0, 27
        mov eax, OFFSET p_67
        call set_limit
        TRY u7
        jmp p_67
        CATCH u7, 6, -1, 28
        mov eax, OFFSET p_66_unknown + 1
        call set_limit
        TRY u8
        jmp p_66_unknown
        CATCH u8, 6, -1, 29
        mov eax, OFFSET p_prefixes_unknown + 1 ; (two prefixes, the first passed on: the opcode past the limit)
        call set_limit
        TRY u9
        jmp p_prefixes_unknown
        CATCH u9, 13, 0, 45
        mov eax, OFFSET p_prefixes_unknown + 2
        call set_limit
        TRY u10
        jmp p_prefixes_unknown
        CATCH u10, 6, -1, 46
        ; far JMPs: to a target past the limit; loading a lower limit, its target just past it; into a flat CS
        mov eax, OFFSET p_across - 1
        call set_limit
        TRY f0
        jmp CODE1M:p_across
        CATCH f0, 13, 0, 30
        cmp dword ptr [last_eip], OFFSET p_across
        CHECK e, 31
        cmp dword ptr [last_cs], CODE1M
        CHECK e, 32
        mov esi, 3                             ; (three times: the later ones' far JMP predicted, its target
f_lower:                                       ; retiring in the clock of its CS load but for the stop)
        mov eax, 0FFFFh
        call set_limit
        mov word ptr [gdt + CODE1M], OFFSET p_lower_target - 1   ; (the GDT's: CS keeps the old limit)
        xor edx, edx
        mov ecx, 3
        TRY f1
        jmp p_lower
        CATCH f1, 13, 0, 33
        cmp dword ptr [last_eip], OFFSET p_lower_target
        CHECK e, 34
        dec esi
        jnz f_lower
        mov eax, OFFSET p_flat + 6               ; (the far JMP's last byte)
        call set_limit
        jmp p_flat
f_back:
        ; REP STOSB across the limit: nothing stored, ECX kept
        mov eax, OFFSET p_string
        call set_limit
        mov edi, OFFSET d_word
        mov ecx, 4
        xor eax, eax
        cld
        TRY s0
        jmp p_string
        CATCH s0, 13, 0, 35
        cmp ecx, 4
        CHECK e, 36
        cmp dword ptr [d_word], 5 + 12345678h
        CHECK e, 37
        ; INT n to a handler past its CS's limit (the frame pushed: the handler's own fault); IRET past it
        mov eax, OFFSET p_handler - 1
        call set_limit
        mov word ptr [idt + 45h * 8 + 2], CODE1M
        mov eax, OFFSET p_handler
        mov word ptr [idt + 45h * 8], ax
        mov ebx, esp
        TRY i0
        int 45h
        CATCH i0, 13, 0, 38
        cmp dword ptr [last_eip], OFFSET p_handler
        CHECK e, 39
        add esp, 12
        cmp esp, ebx
        CHECK e, 40
        pushfd
        push CODE1M
        push OFFSET p_handler
        TRY i1
        iretd
        CATCH i1, 13, 0, 41
        cmp dword ptr [last_eip], OFFSET p_handler
        CHECK e, 42
        cmp esp, ebx
        CHECK e, 43
        mov ax, DATA0
        mov ss, ax
        ; a limit of 4 G: an instruction across it wraps (CODE1M based at 30000h, MOV EAX, imm32 at FFFFFFFDh)
        mov dword ptr [2FFFDh], 345678B8h
        mov byte ptr [30001h], 12h
        mov byte ptr [30002h], 0EAh            ; JMP CODE0:w_back
        mov dword ptr [30003h], OFFSET w_back
        mov word ptr [30007h], CODE0
        mov dword ptr [gdt + CODE1M], 0000FFFFh
        mov dword ptr [gdt + CODE1M + 4], 00CF9A03h
        xor eax, eax
        jmp CODE1M:0FFFFFFFDh
w_back:
        cmp eax, 12345678h
        CHECK e, 44
        PASS

; CS reloaded as CODE1M (base 0) with the limit EAX (below 64 K), by a near call: back at its next instruction
set_limit:
        mov word ptr [gdt + CODE1M], ax
        and byte ptr [gdt + CODE1M + 6], 0F0h
        pop eax
        push CODE1M
        push eax
        retf

; the probes, past the test's code
p_across:
        mov eax, 12345678h
p_add:
        add dword ptr ss:[90000h], 12345678h   ; (36h, 81h, ModRM, disp32, imm32)
p_imul:
        imul eax, dword ptr ss:[90000h], 1000h ; (36h, 69h, ...)
p_shift:
        shl dword ptr ss:[90000h], 3           ; (36h, C1h, ModRM, disp32, imm8)
p_test:
        test dword ptr ss:[90000h], 1          ; (36h, F7h, ...)
p_test_byte:
        test byte ptr ss:[90000h], 1           ; (36h, F6h, ...)
p_write:
        add dword ptr [d_word], 12345678h      ; (81h, ModRM, disp32, imm32)
p_locked:
        lock add dword ptr [d_word], 1
p_ud2:
        ud2
p_bound:
        DB 62h, 05h, 0, 0, 0, 0                ; BOUND (removed: its #UD after the opcode)
p_bt:
        DB 0Fh, 0BAh, 0C0h, 5                  ; BT's group /0 (its #UD after the ModRM)
p_bt_memory:
        DB 0Fh, 0BAh, 05h, 0, 0, 0, 0, 5       ; ... with a displacement
p_lea:
        DB 8Dh, 0C0h                           ; LEA EAX, EAX
p_67:
        DB 67h, 8Bh, 0C1h                      ; 67h MOV EAX, ECX
p_66_unknown:
        DB 66h, 0D6h
p_prefixes_unknown:
        DB 26h, 66h, 0D6h
p_lower:
        div ecx                                ; (slow: the far JMP's micro-ops all done as it retires, so
        nop                                    ; they retire three a clock, its selector's move first in one,
        nop                                    ; its target's NOP last)
        jmp CODE1M:p_lower_target
p_lower_target:
        nop
p_flat:
        jmp CODE0:p_flat_target
p_flat_target:
        jmp f_back
p_string:
        rep stosb
p_handler:
        iretd

        .DATA
d_word  DD 0
