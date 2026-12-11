; tb/core/cpuid.asm: CPUID at every leaf the model tells apart (0, 1, others), each followed by a use of its
; four results, and with EAX the leaf written just before (`make core_system`)
_start:
    mov esp, 1FF0h
    xor eax, eax
    cpuid
    add ecx, ebx
    mov eax, 1
    cpuid
    add edx, eax
    mov eax, 2
    cpuid
    mov eax, 80000000h
    cpuid
    mov eax, 1
    mov ebx, eax
    cpuid
    xor ebx, edx
    xor eax, eax
    cpuid
    jmp $
