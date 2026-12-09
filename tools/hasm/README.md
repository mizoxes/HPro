# HASM: the assembler

HSoC's assembler for its test programs (`tests/asm`, MASM syntax), taken over from h86 on 2026-12-07 (the
user's choice, in place of the GNU assembler). The text below is h86's; its instruction set is HSoC's.

Added for HSoC: MOV to and from DRn and TRn, PUSHFW, POPFW, PUSHAW, POPAW, IRETW, UD2, the x87's 16-bit
state images (MASM's `FNSTENVW`, `FSTENVW`, `FLDENVW`, `FNSAVEW`, `FSAVEW`, `FRSTORW`; the `D` forms are the
plain ones), the relations (`EQ NE LT LE GT GE`), macros (`MACRO`, `LOCAL`, `REPT`, `IF`, `IFDEF`, variables:
"Macros" below) and the `.CODE` and `.DATA` sections. An operand-size prefix where no mnemonic has one is
written `DB 66h` in front of the instruction.

A MASM-style assembler for H86. It knows exactly the H86 instruction set (spec §4.2) and nothing else, and produces a flat binary.

```
hasm input.asm [-o out.bin] [-l out.lst] [-m out.map] [-I dir]...
```
| Option | Output |
|---|---|
| `-o` | flat binary (default: input name with `.bin`) |
| `-l` | listing: address, bytes, source line |
| `-m` | symbol map: address, kind, name |
| `-I` | a directory `INCLUDE` looks in, after the including file's own (up to 8) |

Errors are reported as `file:line: error: message`. The exit status is 0 on success and 1 on assembly errors.

## Source format

```asm
; comment
COUNT   EQU 10                  ; constant (also: COUNT = 10)
start:  mov     ecx, COUNT      ; label: instruction operands
@@:     dec     ecx             ; anonymous local label
        jnz     @B              ; @B = nearest @@ before, @F = nearest after
        mov     eax, table[ecx*4]
        hlt
        ALIGN   4
table   DD      1, 2, 3, 4      ; data label (no colon), MASM style
msg     DB      'Hello', 0, 3 DUP (0)
```

Identifiers and keywords are case-insensitive. Labels may contain letters, digits, `_ @ $ ? .`.

## Operands
| Form | Example |
|---|---|
| register | `eax`, `ax`, `al`, `ah`, `cr0`, `cr2`, `cr3`, `dr0`-`dr7`, `tr3`-`tr7` (control, debug and test registers move to and from 32-bit registers) |
| immediate | `5`, `COUNT*4`, `label` (a bare label is its **address**), `OFFSET label` |
| memory | `[ebx]`, `[ebx+esi*4+8]`, `[label]`, `table[esi]`, `[0x1000]` |
| sized memory | `byte ptr [ebx]`, `word ptr [ebx]`, `dword ptr [ebx]`, `fword ptr [ebx]` (6 bytes: LDS/LSS..., far indirect) |
| short branch | `jmp short target` (error if out of range) |
| segment register | `ds`, `es`, `ss`, `fs`, `gs`, `cs` (`mov ds, ax`, `push fs`, `mov eax, cs`) |
| segment override | `fs:[0]`, `dword ptr gs:[ebx+4]`, `fs:18h` (absolute); an override naming the default segment is dropped, as GNU as does; a standalone prefix before a string instruction: `fs lodsb` |
| far pointer | `jmp 08h:target`, `call 10h:5678h` (selector:offset); indirect `jmp fword ptr [eax]` |

**Brackets always mean memory.** Unlike MASM, HASM does not track variable types: `mov eax, counter` loads the *address* of `counter`, `mov eax, [counter]` loads its value. The size comes from the register operand, or from `PTR` when no register says it (e.g. `inc dword ptr [ebx]`).

Addresses are `base + index*scale + displacement` with 32-bit registers, scale 1/2/4/8, at most one scaled register, and ESP never as an index. A register written with a scale is the index, `[eax*1 + 8]` too (the form with a SIB byte), as in MASM and GNU as; of two plain registers the first is the base.

**An address takes its full size.** An immediate or a displacement that is an address (a label, `$`, `@B`, `@F`, or one of them plus a number) is encoded in 32 bits whatever its value, as MASM and GNU as do, where an address is a linker's to place: `push OFFSET start` is 68 imm32 even with `start` at 0. A number takes the shortest form, and the difference of two labels is a number.

## Numbers and expressions
| Syntax | Meaning |
|---|---|
| `123`, `123d` | decimal |
| `0FFh` | hex (must start with a digit) |
| `0xFF` | hex (C style, accepted for convenience) |
| `1010b`, `17o`, `17q` | binary, octal |
| `'A'`, `'AB'` | character constant (MASM order: first character is the most significant) |
| `$` | address of the current statement |

Operators, low to high precedence: `OR XOR` < `AND` < `NOT` < `EQ NE LT LE GT GE` < `+ -` < `* / MOD SHL SHR` < unary `+ -`, plus `( )`. A relation compares signed values and gives 0FFFFFFFFh if true, else 0. Symbols may be used before they are defined.

## Directives
| Directive | Meaning |
|---|---|
| `ORG addr` | set the current section's address; the first `ORG` before any code sets the image origin |
| `.CODE` / `.DATA` | the section the following lines go to (a source starts in `.CODE`). Each section keeps its own address, so data written between routines is placed in the data's range; `.DATA`'s address is set by an `ORG` inside it, before its first bytes. The image runs from the lowest address to the highest, zeros between |
| `ALIGN n` | pad to a multiple of `n` (a power of two): with NOPs in `.CODE`, with zeros in `.DATA` |
| `name EQU expr` | constant |
| `name = expr` | an assembly-time variable if `expr` is known at that line (see Macros), else a constant |
| `DB`, `DW`, `DD` | bytes / words / dwords: values, strings (`DB` only), `n DUP (value)`, `?` (zero) |
| `INCLUDE "file"` | insert a file (path relative to the including file) |
| `name PROC` / `name ENDP` | procedure bracket (defines `name`) |
| `.KERNEL` / `.USER` | privilege region (see below); default `.KERNEL` |
| `END` | stop assembling |

## Macros
`macro.c` is a text layer in front of the parser, in MASM's forms:

```asm
CHECK   MACRO   cc, n           ; a macro and its parameters
        LOCAL   ok              ; a name that is new in every expansion
        j&cc    ok              ; & joins a parameter to its neighbour: CHECK e, 3 gives je
        mov     eax, n
        hlt
ok:
        ENDM

        CHECK   e, 3            ; a use: each parameter is replaced by its argument's text
        BYTES   <1, 2, 3>       ; <...> is one argument with commas in it

k = 0                           ; an assembly-time variable: it may be set again
        REPT    4               ; the lines up to ENDM, four times
        IF      k MOD 3 EQ 1    ; IF / ELSEIF / ELSE / ENDIF: the first branch whose value is not 0
        nop
        ELSE
        cld
        ENDIF
        mov     edi, 10000h + k * 50h
k = k + 1
        ENDM
```

From the line that sets it, a variable's name stands for its value. The values of `REPT`, `IF` and a variable
must be known where they stand: numbers, variables, macro arguments and the `EQU` constants above them whose
own values were known where they stood; not labels (their values come with the layout). `IFDEF name` and
`IFNDEF name` take the branch by whether the name is defined above the line (a variable, a macro, a label or
a constant): `LIB_FLAT = 1` before an `INCLUDE` selects a part of the included file. Macros and repeats may
hold one another (32 deep) and may define macros.

## Kernel and user code
The CPU doesn't care where an instruction is assembled, but HASM can catch mistakes early. Inside a `.USER` region, kernel-only instructions are an **assembly error** instead of a #GP at run time:

`HLT CLI STI LIDT INVLPG INVD WBINVD MOV CRn IN OUT INS* OUTS* IRET(D)`

Paging (protected vs unprotected) needs no distinction in the assembler, because code is encoded the same either way.

## Prefixes
- `LOCK` is only accepted on read-modify-write instructions with a memory destination: ALU ops except CMP, INC/DEC, NOT/NEG, XCHG, CMPXCHG, XADD, BTS/BTR/BTC.
- `REP`/`REPE`/`REPZ`/`REPNE`/`REPNZ` are for string instructions only. As on the i486, `REPNE` on MOVS/STOS/LODS/INS/OUTS behaves as `REP` (only CMPS/SCAS test ZF), so it is accepted.

## Encoding choices
Where x86 offers more than one encoding, HASM chooses the same one as GNU as, so its output can be compared byte for byte:
- `reg, reg` uses the `r/m, reg` opcode;
- the shortest immediate form (`83 /n ib` for small values), the AL/eAX short forms, and MOV `moffs` for absolute accumulator loads and stores;
- no displacement when it is zero.

Branch displacements, address displacements and immediates start short and only grow during the layout passes, so assembly always converges.

`INT 3` assembles to `CC`. String instructions use the B/W/D forms (`MOVSD`, `STOSB`, …) and take no operands. `PUSHAD`/`POPAD`/`PUSHFD`/`POPFD`/`IRETD` are the 32-bit forms; `IRET` is the same as `IRETD`.

## Tests
`make hasm_check` (`tools/hasm_check.py`): the instruction lines of `tests/hasm/corpus.txt` (every group, size
and addressing mode) and two test programs with GNU `as` twins (`tests/hasm/macros.asm`, `sections.asm`),
each compared byte for byte with GNU `as`, the independent reference. h86's own tree has two more tests (a
branch-size fuzz and the error messages) that are not here yet.

## Source layout
| File | Stage |
|---|---|
| `macro.c` | macros, REPT, IF, variables: source lines → the parser's lines |
| `lex.c` | line → tokens |
| `expr.c` | expressions: parse tree, evaluation |
| `parse.c` | statements, operands, address splitting |
| `encode.c` | instruction table and encoder |
| `asm.c` | symbols, INCLUDE, layout passes, emission, listing, map |
| `main.c` | command line |

## x87

Stage-1 x87 instructions in MASM/Intel form, checked byte for byte against GNU as (`tests/hasm/corpus.txt`):
- registers `ST` and `ST(0)`–`ST(7)`; memory sizes `WORD PTR`, `DWORD PTR`, `QWORD PTR`, `TBYTE PTR`;
- arithmetic `FADD FMUL FSUB FSUBR FDIV FDIVR` (m32/m64, `ST, ST(i)`, `ST(i), ST`), the `P` forms, `FCOM FCOMP FCOMPP FUCOM FUCOMP FUCOMPP`, integer forms `FIADD`…`FIDIVR`, `FICOM(P)`;
- `FLD FST FSTP FILD FIST FISTP FXCH FFREE`, constants, `FCHS FABS FTST FXAM FXTRACT FPREM FSQRT FRNDINT FSCALE FDECSTP FINCSTP FNOP`;
- control `FLDCW F(N)STCW F(N)STSW F(N)STENV FLDENV F(N)SAVE FRSTOR F(N)INIT F(N)CLEX FWAIT/WAIT`; the wait forms emit 9B first.
