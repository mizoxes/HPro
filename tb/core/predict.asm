; tb/core/predict.asm: branch prediction's wrong turns, each trained first so the BTB, its counters and the return
; stack predict, then taken the other way; each path adds its own mark to EDX, so a wrong path shows in the result
; (`make core_predict`, on several buses): a jump hidden in an instruction's bytes (fetch turns there, then the
; instruction runs: its end past the jump's, at it, and crossing into the next block, at it and past it; no path
; writes code: that is M4d's); branches crossing into the
; next block (a carried turn) and branches at a block's end; a conditional that turns from taken to not taken; an
; indirect jump and an indirect call whose targets change; a return stack overflowed by recursion and a return
; whose address was changed on the stack; a jump into a block past its trained branches
_start:
    mov esp, 1FF0h
    xor edx, edx

; a jump hidden in a MOV's immediate: trained by entering at hidden1 (a JMP short to after the MOV), then the MOV
; runs (its end past the jump's: the bytes after the jump are run, then those crossing into the next quarter)
    mov ecx, 8
train1:
    call hidden1_caller
    loop train1
    call mov1
    jmp case2
hidden1_caller:
    mov eax, OFFSET hidden1
    jmp eax
    ALIGN 16
mov1:
    mov eax, 9003EBh                    ; B8 EB 03 90 00: at +1, EB 03 jumps to after1
hidden1 = mov1 + 1
    nop
after1:
    add edx, 1
    add edx, 2
    add edx, 3
    add edx, 4
    add edx, 5
    ret

; a jump hidden at a MOV's end: the MOV ends where the jump's branch does (fetch turned there: the decoder finds
; no branch, a stale entry)
case2:
    mov ecx, 8
train2:
    call hidden2_caller
    loop train2
    call mov2
    jmp case3
hidden2_caller:
    mov eax, OFFSET hidden2
    jmp eax
    ALIGN 16
mov2:
    mov ax, 04EBh                       ; 66 B8 EB 04: at +2, EB 04 jumps over the next four bytes
hidden2 = mov2 + 2
    add edx, 10h                        ; (83 C2 10: then a NOP)
    nop
    add edx, 20h
    ret

; the same, the jump's branch crossing into the next block (its entry carried to the next quarter)
case3:
    mov ecx, 8
train3:
    call hidden3_caller
    loop train3
    call mov3
    jmp case3b
hidden3_caller:
    mov eax, OFFSET hidden3
    jmp eax
    ALIGN 16
    DB 13 DUP (90h)
mov3:
    mov ax, 02EBh                       ; 66 B8 EB at bytes 13 to 15, 02 at the next block's 0
hidden3 = mov3 + 2
    inc edx
    inc edx
    add edx, 200h
    ret

; a jump hidden in a MOV crossing into the next block, the MOV ending past it (the next quarter's jump not at an
; instruction's end)
case3b:
    mov ecx, 8
train3b:
    call hidden3b_caller
    loop train3b
    call mov3b
    jmp case4
hidden3b_caller:
    mov eax, OFFSET hidden3b
    jmp eax
    ALIGN 16
    DB 13 DUP (90h)
mov3b:
    mov eax, 05EB00h                    ; B8 00 EB at bytes 13 to 15, 05 00 at the next block's 0 and 1
hidden3b = mov3b + 2
    inc edx
    inc edx
    inc edx
    inc edx
    add edx, 400h
    ret

; branches crossing into the next block (a CALL and a Jcc) and a RET ending a block: each turn carried or at the
; end, looped (trained), then the conditional not taken
case4:
    mov ecx, 12
loop4:
    call cross4
    dec ecx
    jmp cross4_jcc
    ALIGN 16
    DB 15 DUP (90h)
cross4_jcc:
    jnz loop4                           ; 75 at byte 15, its offset at the next block's 0 (taken while ECX isn't 0)
    add edx, 1000h
    jmp case5
    ALIGN 16
    DB 12 DUP (90h)
cross4:
    call end4                           ; E8 at byte 12, its offset to byte 16
    add edx, 2000h
    ret
    ALIGN 16
    DB 9 DUP (90h)
end4:
    add edx, 4000h                      ; bytes 9 to 14: then a RET ending the block
    ret

; a conditional that turns: taken eight times (its counter at 3), then not taken twice
case5:
    mov ecx, 10
loop5:
    cmp ecx, 3
    ja not5
    add edx, 10000h
not5:
    loop loop5

; an indirect jump and call whose targets change, alternating and then staying
case6:
    mov ecx, 10
    mov ebx, OFFSET target6a
loop6:
    jmp ebx
target6a:
    add edx, 20000h
    mov ebx, OFFSET target6b
    test ecx, 4
    jz next6
    mov ebx, OFFSET target6a
    jmp next6
target6b:
    add edx, 40000h
    mov ebx, OFFSET target6a
next6:
    mov eax, OFFSET routine6a
    test ecx, 1
    jz call6
    mov eax, OFFSET routine6b
call6:
    call eax
    loop loop6
    jmp case7
routine6a:
    add edx, 80000h
    ret
routine6b:
    add edx, 100000h
    ret

; recursion twelve deep (the return stack holds eight), twice; then a return to an address changed on the stack
case7:
    mov ecx, 2
loop7:
    mov eax, 12
    call recurse7
    loop loop7
    call changed7
    add edx, 200000h                    ; skipped: the return goes to returned7
returned7:
    add edx, 400000h
    jmp case8
recurse7:
    add edx, 800000h
    dec eax
    jz bottom7
    call recurse7
bottom7:
    ret
changed7:
    mov dword ptr [esp], OFFSET returned7
    ret

; a block with trained branches before the place a jump enters it
case8:
    mov ecx, 6
loop8:
    call block8
    loop loop8
    mov eax, OFFSET enter8
    call eax
    jmp done
    ALIGN 16
block8:
    jmp short over8                     ; trained: EB at byte 0
    add edx, 1000000h
over8:
    jz enter8
enter8:
    add edx, 2000000h
    ret

done:
    jmp $
