; tb/core/system_flags.asm: the decoded flags (DF, IF, IOPL, ID: hpro_pkg) against the model at every
; retirement (`make core_system`, 8 buses). CLI, STI, CLD and STD back to back and read by PUSHF at once; POPF
; and POPFW of images changing each decoded flag (a redirect) and none (no redirect), POPFW keeping ID; a
; mispredicted branch over CLI and STD whose resteer restores the decoders' flags; always-taken branches seen
; cold, whose fall-through (decoded on the wrong path only) is a lone CLI, then a lone STI; a string after STD
; in the same clock.
_start:
    mov esp, 1FF0h
    cli
    pushfd
    sti
    pushfd
    std
    cld
    pushfd
    pop eax
    pop ebx
    pop ecx
    push 00203A47h                         ; ID, IOPL 3, IF, DF, the status flags
    popfd
    pushfd
    pop edx
    push 00203A47h                         ; the same again: no redirect
    popfd
    pushfw
    xor eax, eax
    push ax                                ; POPFW: IOPL 0, IF and DF clear, ID kept
    popfw
    pushfd
    pop esi
    push 00000202h                         ; ID cleared
    popfd
    pushfd
    pop edi
    ; a resteer over CLI and STD: the branch mispredicted at first (trained later), its path not taken
    mov ecx, 12
    mov edi, 1800h
around:
    test ecx, 1
    jnz skip
    cli
    std
    pushfd
    pop eax
    cld
    sti
skip:
    stosd
    dec ecx
    jnz around
    sti
    cmp esp, 0
    jnz if_kept                            ; taken: only the wrong path clears IF
    cli
    jmp $
if_kept:
    pushfd
    pop eax
    cli
    cmp esp, 0
    jnz if_clear_kept                      ; taken: only the wrong path sets IF
    sti
    jmp $
if_clear_kept:
    pushfd
    pop ebx
    sti
    std
    stosd
    cld
    hlt
