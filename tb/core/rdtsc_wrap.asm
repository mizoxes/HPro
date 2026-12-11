; tb/core/rdtsc_wrap.asm: RDTSCs back to back, run with the counter started just below a wrap of its low
; half (`make core_system`): each RDTSC reads its halves in two micro-ops, and the high half must account for
; a wrap between them
_start:
    rdtsc
    rdtsc
    rdtsc
    rdtsc
    rdtsc
    rdtsc
    rdtsc
    rdtsc
    jmp $
