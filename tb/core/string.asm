; tb/core/string.asm: every string instruction, at each size, without REP and with REP, REPE and REPNE, DF clear
; and set, ECX 0, a segment override on the source, a REPE that stops early, and a REP past a batch (4096
; elements: the sequencer's second setup); REP MOVS and STOS on pointers aligned by 8 (eight bytes a pair, the
; rest one at a time), a copy onto itself, onto bytes 8 on (each pair reading what the one before wrote) and 8
; back, from a source not aligned, from a line not held (its bytes read before its copy loads have them), and
; from the uncached window (on the odd buses); a predicted batch with pairs whose source is no longer aligned; each
; result used after (`make core_string`, on several buses)
_start:
    mov esp, 1FF0h
    mov edi, 3000h                      ; a pattern to copy: 64 dwords
    mov eax, 01020304h
    mov ecx, 64
    rep stosd
    mov dword ptr [3010h], 55AA55AAh
    mov esi, 3000h                      ; without REP, each size
    mov edi, 4000h
    movsb
    movsw
    movsd
    lodsb
    lodsw
    lodsd
    stosb
    stosw
    stosd
    cmpsb
    cmpsw
    cmpsd
    scasb
    scasw
    scasd
    mov esi, 3000h                      ; REP MOVS at each size
    mov edi, 4100h
    mov ecx, 13
    rep movsb
    mov ecx, 7
    rep movsw
    mov ecx, 9
    rep movsd
    mov ecx, 0                          ; ECX 0: nothing moves
    rep movsd
    mov ecx, 5                          ; REP LODS: the last element's
    rep lodsd
    mov esi, 3000h                      ; REPE CMPS stops at the first difference (3010h)
    mov edi, 4100h
    mov ecx, 40
    repe cmpsd
    mov ebx, ecx
    mov edi, 3000h                      ; REPNE SCAS finds 55AA55AAh
    mov eax, 55AA55AAh
    mov ecx, 64
    repne scasd
    add ebx, ecx
    mov edi, 3000h                      ; REPE SCAS runs out
    mov eax, 01020304h
    mov ecx, 4
    repe scasd
    std                                 ; DF set: down
    mov esi, 30FCh
    mov edi, 42FCh
    mov ecx, 10
    rep movsd
    mov ecx, 6
    rep stosw
    mov esi, 30FFh
    mov edi, 30FFh
    mov ecx, 8
    repe cmpsb
    cld
    mov esi, 3000h                      ; a segment override on the source
    mov edi, 4400h
    mov ecx, 3
    es rep movsd
    mov edi, 5000h                      ; a REP past a batch: 5000 bytes
    mov al, 0A5h
    mov ecx, 5000
    rep stosb
    mov esi, 5000h
    mov edi, 6400h
    mov ecx, 4100
    rep movsb
    mov esi, 3000h                      ; pairs: onto bytes 8 on, the copy repeating the first two dwords
    mov edi, 3008h
    mov ecx, 20
    rep movsd
    mov esi, 3100h                      ; onto itself: one at a time
    mov edi, 3100h
    mov ecx, 9
    rep movsd
    mov esi, 3003h                      ; from a source not aligned: one at a time
    mov edi, 4600h
    mov ecx, 11
    rep movsd
    mov esi, 3010h                      ; onto bytes 8 back
    mov edi, 3008h
    mov ecx, 12
    rep movsd
    mov dword ptr [5800h], 11111111h    ; pairs of dwords that differ, each half read at once, and once
                                        ; more after the copy has its bytes (behind a divide: the copy's
                                        ; stores not yet written)
    mov dword ptr [5804h], 22222222h
    mov dword ptr [5808h], 33333333h
    mov dword ptr [580Ch], 44444444h
    mov eax, 0FFFFFFFFh
    xor edx, edx
    mov ecx, 3
    div ecx
    mov esi, 5800h
    mov edi, 5900h
    mov ecx, 4
    rep movsd
    mov eax, dword ptr [5904h]
    mov ebx, dword ptr [5908h]
    mov edx, dword ptr [590Ch]
    mov ecx, 1                          ; (the address after three multiplies)
    imul ecx, ecx
    imul ecx, ecx
    imul ecx, ecx
    mov esi, dword ptr [ecx+590Bh]       ; (590Ch: a pair's upper half)
    mov esi, 7000h                      ; from a line not held: its copy read at once
    mov edi, 7800h
    mov ecx, 4
    rep movsd
    mov eax, dword ptr [7804h]
    mov dword ptr [0F400h], 55555555h   ; from the uncached window (the odd buses)
    mov dword ptr [0F404h], 66666666h
    mov esi, 0F400h
    mov edi, 4A00h
    mov ecx, 2
    rep movsd
    mov eax, dword ptr [4A04h]
    mov ebx, 4                          ; a REP the sequencer predicts from its last two setups (its
again:                                  ; registers set so the front end can't know them): pairs, until
    cmp ebx, 1                          ; the last time its source isn't aligned
    setz cl
    movzx esi, cl
    add esi, 3000h
    mov edi, ebx
    and edi, 0
    add edi, 4B00h
    mov ecx, edi
    and ecx, 0
    add ecx, 9
    rep movsd
    dec ebx
    jnz again
    mov edi, 4700h                      ; STOSW and STOSB: the element repeated in a pair, and the rest
    mov ax, 0BEEFh
    mov ecx, 11
    rep stosw
    mov al, 5Ah
    mov ecx, 21
    rep stosb
    mov edx, 80h                        ; INS and OUTS at a port
    mov edi, 4800h
    mov ecx, 3
    rep insb
    insd
    mov esi, 3000h
    mov ecx, 2
    rep outsw
    outsb
    mov eax, dword ptr [4100h]
    add eax, dword ptr [6400h + 4099]
    add eax, dword ptr [4800h]
    jmp $
