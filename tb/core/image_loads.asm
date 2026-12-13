; tb/core/image_loads.asm: M6c3c's x87 images loaded across a segment's bounds, against the model at every
; retirement (`make core_system`, 8 buses), through HSoC's testlib. The model reads FLDENV's and FRSTOR's
; whole image first, unit by unit (dwords, or words for a 16-bit image), each checked, so a fault applies none
; of it: the x87's state, compared at every retirement, stays. In SMALL0 (limit FFFh): images ending at the
; limit load (the 16-bit FRSTOR's too: 94 bytes, its last window a word), and ones crossing it fault, in the header
; or the registers, 4-aligned and not (the assist's long form), ES loaded just before; through SS past STACK0LIM's limit (#SS);
; below DOWN0's limit (expand-down) and across 4 G there; across 4 G in a flat segment, loading with every
; unit within and faulting with one across 4 G.
        INCLUDE "testlib.inc"
tests:
        ; the images: a state unlike FNINIT's (CW 0B7Fh, three registers), saved
        fninit
        fldcw word ptr [control]
        fldpi
        fld1
        fldl2t
        fnsave [image32]
        fldcw word ptr [control]
        fldpi
        fld1
        fldl2t
        DB 66h
        fnsave [image16]
        fninit
        mov ax, SMALL0
        mov es, ax
        ; ending at the limit: FLDENV (28 bytes at FE4h), FRSTOR (108 at F94h), the 16-bit FRSTOR (94 at FA2h),
        ; FRSTOR not 4-aligned (at F93h: the long form)
        mov edi, 0FE4h
        mov ecx, 28
        call place32
        fldenv es:[0FE4h]
        call control_was_loaded
        CHECK e, 1
        mov edi, 0F94h
        mov ecx, 108
        call place32
        frstor es:[0F94h]
        call control_was_loaded
        CHECK e, 2
        mov edi, 0FA2h
        mov ecx, 94
        call place16
        DB 66h
        frstor es:[0FA2h]
        call control_was_loaded
        CHECK e, 3
        mov edi, 0FA0h                         ; (4-aligned, its windows': the last a word, within the limit)
        mov ecx, 94
        call place16
        DB 66h
        frstor es:[0FA0h]
        call control_was_loaded
        CHECK e, 26
        mov edi, 0F93h
        mov ecx, 108
        call place32
        frstor es:[0F93h]
        call control_was_loaded
        CHECK e, 4
        ; crossing the limit: nothing applied
        TRY a0
        fldenv es:[0FF0h]                      ; (its fifth dword)
        CATCH a0, 13, 0, 5
        TRY a1
        frstor es:[0F98h]                      ; (its last dword)
        CATCH a1, 13, 0, 6
        TRY a2
        frstor es:[0FE0h]                      ; (in the header)
        CATCH a2, 13, 0, 7
        TRY a3
        frstor es:[0F96h]                      ; (not 4-aligned: the long form's)
        CATCH a3, 13, 0, 8
        TRY a4
        DB 66h
        fldenv es:[0FF4h]
        CATCH a4, 13, 0, 9
        TRY a5
        DB 66h
        frstor es:[0FA4h]                      ; (its last word)
        CATCH a5, 13, 0, 10
        call control_was_kept
        CHECK e, 11
        ; ES loaded just before (the check waits for the load to commit): flat DATA0's, then SMALL0's
        mov ax, DATA0
        mov es, ax
        mov ax, SMALL0
        mov es, ax
        TRY a6
        fldenv es:[0FF0h]
        CATCH a6, 13, 0, 24
        call control_was_kept
        CHECK e, 25
        ; through SS past STACK0LIM's limit: #SS(0)
        mov ax, STACK0LIM
        mov ss, ax
        TRY s0
        DB 36h
        fldenv [7FFF0h]
        CATCH s0, 12, 0, 12
        mov ax, DATA0
        mov ss, ax
        call control_was_kept
        CHECK e, 13
        ; expand-down (DOWN0: offsets above FFFh): at 1000h it loads; at FFCh, or across 4 G, it faults
        mov ax, DOWN0
        mov es, ax
        mov edi, 1000h
        mov ecx, 28
        call place32
        fldenv es:[1000h]
        call control_was_loaded
        CHECK e, 14
        TRY d0
        fldenv es:[0FFCh]
        CATCH d0, 13, 0, 15
        TRY d1
        fldenv es:[0FFFFFFF8h]
        CATCH d1, 13, 0, 16
        call control_was_kept
        CHECK e, 17
        ; across 4 G in a flat segment (GATE0's slot made one, based at 100000h): every unit within loads (at
        ; FFFFFFF8h, its units wrapping to offset 0; FRSTOR at FFFFFFF0h; the 16-bit FRSTOR at FFFFFFFEh, the
        ; long form's); a dword across 4 G (at FFFFFFFAh) faults
        mov dword ptr [gdt + GATE0], 0000FFFFh
        mov dword ptr [gdt + GATE0 + 4], 00CF9210h
        mov ax, GATE0
        mov es, ax
        mov edi, 0FFFFFFF0h
        mov ecx, 108
        call place32
        fldenv es:[0FFFFFFF0h]
        call control_was_loaded
        CHECK e, 18
        mov edi, 0FFFFFFF8h
        mov ecx, 28
        call place32
        fldenv es:[0FFFFFFF8h]
        call control_was_loaded
        CHECK e, 19
        mov edi, 0FFFFFFF0h
        mov ecx, 108
        call place32
        frstor es:[0FFFFFFF0h]
        call control_was_loaded
        CHECK e, 20
        mov edi, 0FFFFFFFEh
        mov ecx, 94
        call place16
        DB 66h
        frstor es:[0FFFFFFFEh]
        call control_was_loaded
        CHECK e, 21
        TRY w0
        fldenv es:[0FFFFFFFAh]
        CATCH w0, 13, 0, 22
        call control_was_kept
        CHECK e, 23
        mov ax, DATA0
        mov es, ax
        PASS

; the image at ES:EDI, ECX bytes of it (its 32-bit or 16-bit form)
place32:
        mov esi, OFFSET image32
        rep movsb
        ret
place16:
        mov esi, OFFSET image16
        rep movsb
        ret
; ZF: the control word is the image's (then FNINIT for the next), or still FNINIT's
control_was_loaded:
        fnstcw word ptr [stored_control]
        fninit
        cmp word ptr [stored_control], 0B7Fh
        ret
control_was_kept:
        fnstcw word ptr [stored_control]
        cmp word ptr [stored_control], 037Fh
        ret

        .DATA
control DW 0B7Fh
stored_control DW 0
        ALIGN 4
image32 DB 108 DUP (0)
image16 DB 94 DUP (0)
