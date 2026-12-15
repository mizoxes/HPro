; tb/core/interrupts.asm: M6d's external events against the model at every retirement (`make core_interrupts`, 8
; buses), through HSoC's testlib. The program asks the testbench for each event (a dword OUT to IRQ_PORT: bits
; 15:0 the delay in clocks, bit 16 NMI, else INTR with its vector in bits 31:24); the model takes each at the
; boundary the core took it at, so the checks here are of counts, never of exact places. INTR held off by IF
; clear, then taken past STI's shadow; HLT woken by INTR, and by NMI with IF clear; NMI blocked from its
; delivery to its IRET, a second one held pending meanwhile and taken after it; STI's then POP SS's shadow over
; the next instruction; INTR and NMI during REP strings longer than a batch (taken between batches, ECX not yet
; 0); STI then HLT with INTR waiting (taken once at rest, after the halt cycle), and NMI's delay swept over an
; HLT; NMI ending a shutdown; NMI and INTR together (NMI's delivery whole first); and a
; sweep of the delay over a run of instructions with an INTO trap (no event inside its delivery), head accesses
; (IN, OUT, a locked add), decoded flags (CLI, STI, POPF) and MOV SS, so the event lands at each boundary and
; none.
IRQ_PORT EQU    0FFE4h
VECTOR   EQU    30h
INTR_NOW EQU    VECTOR SHL 24                   ; INTR at once
NMI_NOW  EQU    10000h                          ; NMI at once
BOTH_NOW EQU    20000h OR INTR_NOW              ; NMI and INTR at once
    INCLUDE "testlib.inc"

; ask for an event (the request in EAX), EDX kept
ASK     MACRO   request
        push    edx
        push    eax
        mov     dx, IRQ_PORT
        mov     eax, request
        out     dx, eax
        pop     eax
        pop     edx
        ENDM
; spin n times (ECX kept): time for an event to arrive
SPIN    MACRO   n
        LOCAL   again
        push    ecx
        mov     ecx, n
again:  nop
        dec     ecx
        jnz     again
        pop     ecx
        ENDM
; fail n unless the dword at `counter` is `value`
COUNTS  MACRO   counter, value, n
        cmp     dword ptr [counter], value
        CHECK   e, n
        ENDM

tests:
    SET_GATE VECTOR, on_intr
    SET_GATE 2, on_nmi
    SET_GATE 4, on_overflow
; ---- INTR held off while IF is clear, taken past STI's shadow ----
    cli
    ASK INTR_NOW
    SPIN 300
    COUNTS intr_count, 0, 1
    sti
    mov ebx, [intr_count]                       ; (STI's shadow: not yet)
    cmp ebx, 0
    CHECK e, 2
    SPIN 40
    COUNTS intr_count, 1, 3
; ---- HLT woken by INTR, and by NMI with IF clear ----
    ASK (INTR_NOW OR 200)
    sti
    hlt                                         ; (STI's shadow covers it: the event wakes it)
    COUNTS intr_count, 2, 4
    cli
    ASK (NMI_NOW OR 200)
    hlt
    COUNTS nmi_count, 1, 5
; ---- NMI blocked to its IRET: one asked inside the handler is taken after it ----
    mov byte ptr [nmi_again], 1
    ASK NMI_NOW
    SPIN 300                                    ; (the handler asks again, waits, and checks none came)
    COUNTS nmi_count, 3, 6
    cmp dword ptr [nmi_nested], 0
    CHECK e, 7
; ---- STI's then POP SS's shadow over the next instruction ----
    cli
    ASK INTR_NOW
    SPIN 300
    mov ebx, [intr_count]
    push ss
    sti
    pop ss                                      ; (STI's shadow, then POP SS's)
    mov ecx, [intr_count]                       ; (still in POP SS's shadow: not yet)
    cmp ecx, ebx
    CHECK e, 8
    SPIN 40
    inc ebx
    cmp [intr_count], ebx
    CHECK e, 9
; ---- INTR and NMI during REP strings of more than a batch ----
    cld
    mov ebx, [intr_count]
    ASK (INTR_NOW OR 400)
    mov edi, OFFSET buffer
    mov eax, 5A5A5A5Ah
    mov ecx, 10000
    rep stosd
    SPIN 40
    inc ebx
    cmp [intr_count], ebx
    CHECK e, 10
    cmp dword ptr [intr_ecx], 0                 ; (taken inside the string)
    CHECK ne, 13
    mov ebx, [nmi_count]
    ASK (NMI_NOW OR 300)
    mov esi, OFFSET buffer
    mov edi, OFFSET buffer + 1
    mov ecx, 9000
    rep movsb                                   ; (overlapping: one byte at a time)
    SPIN 40
    inc ebx
    cmp [nmi_count], ebx
    CHECK e, 11
    cmp dword ptr [nmi_ecx], 0
    CHECK ne, 14
; ---- STI then HLT with INTR waiting: STI's shadow lets HLT retire, and the core rests before it is taken ----
    cli
    mov ebx, [intr_count]
    ASK INTR_NOW
    SPIN 40
    sti
    hlt
    inc ebx
    cmp [intr_count], ebx
    CHECK e, 16
; ---- NMI's delay swept over an HLT: taken before it (the handler skips it), or at rest once the halt cycle ran ----
    xor esi, esi
nmi_over_hlt:
    mov ebx, [nmi_count]
    mov eax, esi
    or eax, NMI_NOW
    mov dx, IRQ_PORT
    out dx, eax
resting_hlt:
    hlt
    inc ebx
    cmp [nmi_count], ebx
    CHECK e, 18
    inc esi
    cmp esi, 40
    jne nmi_over_hlt
; ---- NMI and INTR together: NMI's delivery runs whole, its handler (IF clear) to its IRET, then INTR ----
    mov ebx, [nmi_count]
    mov edi, [intr_count]
    ASK BOTH_NOW
    SPIN 300
    inc ebx
    cmp [nmi_count], ebx
    CHECK e, 19
    inc edi
    cmp [intr_count], edi
    CHECK e, 20
; ---- NMI ends a shutdown: #GP's delivery meets a gate not present (#NP), so #DF's, whose gate isn't present
; either; the NMI handler mends both and resumes past the faulting instruction ----
    mov ebx, [nmi_count]
    mov byte ptr [nmi_resumes], 1
    and byte ptr [idt + 13 * 8 + 5], 7Fh
    and byte ptr [idt + 8 * 8 + 5], 7Fh
    ASK (NMI_NOW OR 400)
    mov ax, 0FFF8h                              ; (past the GDT's limit: #GP)
    mov ds, ax
after_shutdown:
    inc ebx
    cmp [nmi_count], ebx
    CHECK e, 17
; ---- the delay swept over a run of boundaries: a trap's delivery, head accesses, decoded flags, MOV SS ----
    xor esi, esi                                ; (the delay)
sweep:
    mov ebx, [intr_count]
    mov edi, [overflow_count]
    mov eax, esi
    or eax, INTR_NOW
    mov dx, IRQ_PORT
    out dx, eax
    mov al, 7Fh
    add al, 1                                   ; (OF set)
    into
    mov dx, 80h
    in al, 60h
    out 61h, al
    lock add dword ptr [shared], esi
    in al, dx
    cli
    pushfd
    sti
    popfd
    mov ax, ss
    mov ss, ax
    xchg [shared], ecx
    sti
    SPIN 40
    inc ebx
    cmp [intr_count], ebx
    CHECK e, 12
    inc edi
    cmp [overflow_count], edi
    CHECK e, 15
    inc esi
    cmp esi, 60
    jne sweep
    PASS

on_intr:
    inc dword ptr ss:[intr_count]
    mov ss:[intr_ecx], ecx
    iretd

on_overflow:
    inc dword ptr ss:[overflow_count]
    iretd

on_nmi:
    inc dword ptr ss:[nmi_count]
    mov ss:[nmi_ecx], ecx
    cmp dword ptr ss:[esp], OFFSET resting_hlt  ; (taken before the HLT: skip it)
    jne nmi_hlt_passed
    inc dword ptr ss:[esp]
nmi_hlt_passed:
    cmp byte ptr ss:[nmi_resumes], 0
    je nmi_not_resuming
    mov byte ptr ss:[nmi_resumes], 0
    or byte ptr ss:[idt + 13 * 8 + 5], 80h
    or byte ptr ss:[idt + 8 * 8 + 5], 80h
    mov dword ptr ss:[esp], OFFSET after_shutdown
    iretd
nmi_not_resuming:
    cmp byte ptr ss:[nmi_again], 0
    je nmi_done
    mov byte ptr ss:[nmi_again], 0
    push eax
    push edx
    mov dx, IRQ_PORT
    mov eax, NMI_NOW
    out dx, eax
    mov eax, ss:[nmi_count]
    push ecx
    mov ecx, 300
nmi_wait:
    dec ecx
    jnz nmi_wait
    pop ecx
    cmp eax, ss:[nmi_count]                     ; (blocked: none nested)
    je nmi_alone
    inc dword ptr ss:[nmi_nested]
nmi_alone:
    pop edx
    pop eax
nmi_done:
    iretd

    .DATA
intr_count  DD  0
nmi_count   DD  0
nmi_again   DB  0
nmi_nested  DD  0
intr_ecx    DD  0                               ; ECX as each handler was entered
nmi_ecx     DD  0
overflow_count DD 0
nmi_resumes DB  0                               ; the next NMI ends a shutdown: resume at after_shutdown
shared      DD  0
    ALIGN 16
buffer      DD  10001 DUP (0)
