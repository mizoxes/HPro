; tb/core/smc.asm: self-modifying code against an out-of-order core (M4d2, step4_plan.md), beyond HSoC's
; tests/cpu/smc.asm (which `make core_directed` runs too): each patched instruction adds its immediate into EBX,
; so a stale byte run shows in the result. Each case runs in a loop with a new value each time, so the code is
; in the code cache, and in flight, as the store writes it:
;   1. the store's address late (a divide's): the patched instruction, just after it, fetched long before;
;      then an instruction further on, past a taken jump, and one whose immediate crosses into the next line;
;      then a store crossing from a line never fetched (jumped over) into the patched one
;   2. the store behind older stores that miss in the data cache (it waits in the store queue, its address
;      known) and the patched code just after; then a store crossing from a line jumped over, its patched code
;      48 instructions on (fetched as the store waits)
;   3. code written into a line never run (dirty in the data cache), called, then written again and called
;      (the same line, cached as code), one routine crossing a line
;   4. code written by the string instructions: REP STOSB and REP STOSD fill a buffer with INC EBX and a RET,
;      REP MOVSB copies a routine whose immediate a store then patches
;   5. a decode redirect in every iteration of a loop (a jump hidden in a MOV's immediate, trained, then the MOV
;      run: fetch turns at the jump, back to the loop's first line, and decode finds none): the code lines in
;      flight are cut back at each, or the copies of the loop's lines fetched on the wrong path stay, each
;      holding the head back at it, and they pile up until fetch waits forever
; A crossing store writes 90h 90h at its first line's end (never run), then MOV EDI's opcode (BFh) and the
; immediate's low byte: ECX = ESI << 24 | 0BF9090h.
_start:
    mov esp, 1FF0h
    xor ebx, ebx
    cld

; 1. a late address: the divide gives the patched immediate's address
    mov esi, 4
case1:
    mov eax, OFFSET p1a + 1
    shl eax, 2
    xor edx, edx
    mov ecx, 4
    div ecx
    lea ecx, [esi + 1000h]
    mov [eax], ecx
p1a: mov edi, 0
    add ebx, edi
    mov eax, OFFSET p1b + 1
    shl eax, 2
    xor edx, edx
    mov ecx, 4
    div ecx
    lea ecx, [esi + 2000h]
    mov [eax], ecx
    jmp p1b
    nop
    nop
p1b: mov edi, 0
    add ebx, edi
    jmp case1_cross
    ALIGN 16
    DB 12 DUP (90h)
case1_cross:
    mov eax, OFFSET p1c + 1
    shl eax, 2
    xor edx, edx
    mov ecx, 4
    div ecx
    lea ecx, [esi + 3000h]
    mov [eax], ecx
p1c: mov edi, 0
    add ebx, edi
    mov eax, OFFSET p1d - 2
    shl eax, 2
    xor edx, edx
    mov ecx, 4
    div ecx
    mov ecx, esi
    shl ecx, 24
    or ecx, 0BF9090h
    mov [eax], ecx
    jmp p1d
    ALIGN 16
    DB 16 DUP (90h)
p1d: mov edi, 0
    add ebx, edi
    dec esi
    jnz case1

; 2. behind stores that miss: each loop's four stores to lines 8 KB apart (one set, other tags), then the patch
    mov esi, 4
    mov ebp, 40000h
case2:
    mov [ebp], esi
    mov [ebp + 2000h], esi
    mov [ebp + 4000h], esi
    mov [ebp + 6000h], esi
    add ebp, 8040h
    lea ecx, [esi + 5000h]
    mov dword ptr [p2 + 1], ecx
p2: mov edi, 0
    add ebx, edi
    dec esi
    jnz case2
    mov esi, 4
    mov ebp, 50000h
case2b:
    mov [ebp], esi
    mov [ebp + 2000h], esi
    mov [ebp + 4000h], esi
    mov [ebp + 6000h], esi
    add ebp, 8040h
    mov ecx, esi
    shl ecx, 24
    or ecx, 0BF9090h
    mov dword ptr [p2b - 2], ecx
    DB 48 DUP (42h)               ; INC EDX
    jmp p2b
    ALIGN 16
    DB 16 DUP (90h)
p2b: mov edi, 0
    add ebx, edi
    dec esi
    jnz case2b

; 3. code written into data lines, then called: MOV EAX, imm32 (B8 imm32); ADD EBX, EAX (01 C3); RET (C3)
    mov esi, 4
case3:
    mov edi, 8000h
    call write_routine
    call edi
    mov edi, 801Ch                ; across a line
    call write_routine
    call edi
    dec esi
    jnz case3

; 4. string instructions write code
    mov esi, 3
case4:
    mov edi, 8100h                ; INC EBX (43h) 21 times, by bytes, then RET
    mov ecx, 21
    mov al, 43h
    rep stosb
    mov byte ptr [edi], 0C3h
    mov eax, 8100h
    call eax
    mov edi, 8180h                ; INC EBX four at a time, 6 dwords, then RET
    mov ecx, 6
    mov eax, 43434343h
    rep stosd
    mov byte ptr [edi], 0C3h
    mov eax, 8180h
    call eax
    mov edi, 8200h                ; the routine copied, its immediate patched
    mov ecx, routine_end - routine
    mov edx, esi                  ; (MOVSB's source: ESI)
    mov esi, OFFSET routine
    rep movsb
    mov esi, edx
    lea ecx, [esi + 7000h]
    mov dword ptr [8201h], ecx
    mov eax, 8200h
    call eax
    dec esi
    jnz case4

; 5. a decode redirect every iteration: a loop over four lines, the hidden jump in its last (trained each time
;    through train5), turning back to its first
    mov ecx, 64
    jmp loop5
    ALIGN 16
back5:
    ret                           ; (entered by the hidden jump alone, in training)
loop5:
    call train5
    DB 42 DUP (43h)               ; INC EBX
mov5:
    mov eax, 90CDEBh              ; B8 EB CD 90 00: at +1, EB CD jumps back to back5
hidden5 = mov5 + 1
    loop loop5
    jmp $
train5:
    mov eax, OFFSET hidden5
    jmp eax

; MOV EAX, ESI * 100h + EDI's low byte; ADD EBX, EAX; RET, written at EDI
write_routine:
    mov byte ptr [edi], 0B8h
    mov eax, esi
    shl eax, 8
    mov edx, edi
    mov al, dl
    mov [edi + 1], eax
    mov word ptr [edi + 5], 0C301h
    mov byte ptr [edi + 7], 0C3h
    ret

routine:
    mov eax, 0
    add ebx, eax
    ret
routine_end:
