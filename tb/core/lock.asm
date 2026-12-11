; tb/core/lock.asm: the locked forms on lines the data cache doesn't hold (its store misses: it goes to the
; write buffer whole without parking), on lines it holds clean and dirty, crossing a dword and a line, and in the uncached
; window (the top 8 KB, for odd bus seeds); each result used after (`make core_lock`, on several buses)
_start:
    mov esp, 1FF0h
    mov eax, 5
    mov ecx, 3
    mov edx, 9
    lock add dword ptr [3000h], eax         ; lines not held
    xchg dword ptr [3104h], ecx
    lock xadd word ptr [3202h], dx
    lock inc byte ptr [3301h]
    lock cmpxchg dword ptr [3400h], edx
    lock bts dword ptr [3500h], 7
    mov ebx, dword ptr [3600h]              ; a line held clean
    lock sub dword ptr [3600h], ecx
    mov dword ptr [3700h], 11h              ; a line held dirty
    lock not dword ptr [3700h]
    lock or dword ptr [380Eh], eax          ; crossing a dword
    xchg dword ptr [390Eh], edx             ; crossing a line, half of it held
    mov esi, dword ptr [3910h]
    lock neg word ptr [3A0Fh]
    lock and dword ptr [0E100h], eax        ; the uncached window (odd seeds)
    xchg byte ptr [0E203h], cl
    lock adc dword ptr [0FFEEh], ecx        ; crossing a line in the window, held nowhere
    lock btc word ptr [3B00h], ax
    mov eax, dword ptr [3000h]
    add eax, dword ptr [3104h]
    add eax, dword ptr [3700h]
    add eax, dword ptr [390Ch]
    add eax, dword ptr [0E100h]
    jmp $
