; tb/core/write_back.asm: WBINVD and INVD (M6a: the data cache's walk, INVD writing back too) against the model
; and memory at every retirement (`make core_system`, 8 buses). Dirty lines in every way of a run of sets, five
; tags a set (one evicted), then WBINVD; loads and stores while its walk runs, into lines it has passed and lines
; it hasn't; a code miss in a far line during the walk; WBINVD again before the walk ends (it starts over); INVD
; with dirty lines, each read back at once; MOV to and from the system registers between.
_start:
    mov esp, 1FF0h
    mov ebx, 10000h                        ; five tags 8 KB apart (a way's span), 64 lines each
    mov ecx, 64
fill:
    mov [ebx], ecx
    mov [ebx + 2000h], ecx
    mov [ebx + 4000h], ecx
    mov [ebx + 6000h], ecx
    mov [ebx + 8000h], ecx
    mov [ebx + 8], ebx
    add ebx, 16
    dec ecx
    jnz fill
    wbinvd
    mov eax, [10000h]                      ; a load the walk hasn't reached
    mov [10010h], eax                      ; ... and a store
    mov ecx, 2000
wait1:
    dec ecx
    jnz wait1
    mov edx, [10400h + 2000h]              ; a line the walk has passed by now (or not: either holds)
    add [103F0h], edx
    jmp far_code
back:
    wbinvd
    mov eax, cr0
    wbinvd                                 ; again: the walk starts over
    mov [10020h], eax
    mov ebx, 10000h
    mov ecx, 16
dirty:
    mov [ebx + 4], ecx
    add ebx, 16
    dec ecx
    jnz dirty
    invd                                   ; the dirty lines written back, then read
    mov eax, [10004h]
    mov edx, [100F4h]
    add eax, edx
    mov [10030h], eax
    sgdt fword ptr [10040h]
    mov ecx, 3000
wait2:
    dec ecx
    jnz wait2
    hlt

    org 9000h
far_code:                                  ; a code line no fetch has brought
    mov esi, [10008h]
    jmp back
