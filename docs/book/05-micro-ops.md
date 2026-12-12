# 5. Micro-ops

An x86 instruction may read memory, compute, and write memory, all at once.
HPro splits it the Pentium Pro's way into micro-ops that each do one of those
things. The out-of-order engine then knows only a few simple kinds of
operation. The micro-op and its types are in `rtl/core/hpro_pkg.sv`.

## 5.1 The split

At most four kinds of micro-op make up an instruction:
- **a load** from memory (or an I/O port) into a register;
- **the operation**, on registers;
- **a store address**, which computes where a store goes;
- **store data**, which supplies what it writes.

The store's two halves are separate micro-ops, as on the P6. A store's
address is often known long before its data, and a load that follows can be
checked against the address while the data is still being computed.

Between an instruction's micro-ops, a value passes through **the temporary
register**: a ninth register that rename maps like the eight GPRs, but that
software never sees. A second temporary carries a second value where two
pass at once (SHLD m, r, CL's count beside the loaded operand; BT m, r's
address beside its value). So `add [ebx+8], eax` becomes:

| micro-op | reads | writes |
|---|---|---|
| load `[ebx+8]` | EBX | temporary |
| add | temporary, EAX | temporary, flags |
| store address `[ebx+8]` | EBX | (store queue) |
| store data | temporary | (store queue) |

## 5.2 Forms and roles

The decoder does not decode micro-op by micro-op. Each instruction has a
**form** (`form_t`), worked out once from its opcode, map and 66h prefix (in
`opcode_form.sv`). The form lists the **roles** of its micro-ops in order
(`form_sequence`). The roles:
- `ROLE_LOAD`;
- `ROLE_PRE` and `ROLE_POST`: the moves around the operation, or its second
  half (MUL's high half into EDX, DIV's remainder, XCHG's swap through the
  temporary, LEAVE's ESP from EBP);
- `ROLE_OPERATION`;
- `ROLE_STORE_ADDRESS` and `ROLE_STORE_DATA`;
- `ROLE_ADJUST`: the stack pointer's move for PUSH, POP, CALL, RET, LEAVE;
- `ROLE_BRANCH`: the jump that ends CALL, RET, LOOP and JMP m.

For example:

| form | instructions | micro-ops |
|---|---|---|
| FORM_OPERATION | ADD r, r; MOV r, imm; Jcc | operation |
| FORM_LOAD | MOV r, m; IN | load |
| FORM_LOAD_OPERATION | ADD r, m | load, operation |
| FORM_READ_MODIFY_WRITE | ADD m, r | load, operation, store address, store data |
| FORM_STORE | MOV m, r | store address, store data |
| FORM_PUSH | PUSH r | store address, store data, adjust |
| FORM_POP | POP r | load, adjust |
| FORM_CALL | CALL rel | store address, store data, adjust, branch |
| FORM_RETURN | RET | load, adjust, branch |
| FORM_LOOP | LOOP | operation (ECX's decrement), branch |
| FORM_LEAVE | LEAVE | pre (ESP from EBP), load, adjust |

The decoder builds each role's micro-op whole and places them in the form's
order. Up to four come from one decoder in a clock. An instruction with more
(CMPXCHG m, r has six) gives the rest in a second clock. A few longer ones
are **routines** (`routine.sv`): PUSHA, POPA, ENTER and BT* m, r, each a
fixed sequence over several clocks. The string instructions have a sequencer
of their own (chapter 9).

## 5.3 What a micro-op carries

`uop_t` has the fields a scheduler and a port need:
- `kind` and `function_code`: what it does (below);
- `size`: byte, word, dword, or eight bytes (a fast string's pair);
- `destination`, `source_a`, `source_b`, each a renamed register with a
  high-byte flag (AH, CH, DH, BH);
- whether it reads or writes the flags;
- an immediate, which is also a displacement, a branch target, or an indirect
  jump's predicted target;
- an address's scale and segment.

It also carries what retirement and recovery need:
- the instruction's `eip` and `length`;
- whether this micro-op is the instruction's `last` (or `exits` it early: a
  REPE's exit);
- a branch's kind and its BTB note (what fetch found for it, for training);
- `predicted_taken`;
- `front`: the front end's state before its instruction (chapter 7).

The kinds (`kind_t`):
- the ALU group, INC/DEC, NOT, NEG;
- MOVE, the shifter, LEA;
- CONVERT (CBW, CWDE, CWD, CDQ, MOVZX, MOVSX, BSWAP);
- FLAGS (CLC, STC, CMC, LAHF, SAHF, CLD, STD, PUSHF, POPF);
- SETcc, SELECT (CMPXCHG's conditional write);
- the bit unit (BT*, BSF, BSR);
- three branch kinds (relative, LOOP on ECX, and indirect);
- MULTIPLY, DIVIDE;
- SYSTEM (CPUID, RDTSC, and the string sequencer's setup and check);
- LOAD, STORE_ADDRESS, STORE_DATA.

## 5.4 The third source

A micro-op has two operands and, for most, the flags as a third source. A
micro-op that writes only part of a register reads the register's old value
in that third slot instead (`reads_destination`):
- a narrow load: `mov al, [x]` merges its byte into EAX;
- a narrow multiply.

So a narrow write takes no extra merge micro-op and costs no extra clock, as
on the Pentium Pro. The same slot carries a divide's dividend (EDX:EAX) and a
double shift's other operand.

## 5.5 Flags that are not renamed

DF and ID live in the decoders, not in rename. The decoders pass DF from one
instruction to the next as they decode, CLD and STD change it, and it reaches
the string micro-ops that need it. A POPF that changes DF or ID redirects to
the next instruction when it retires, so the decoders start again from the
committed values (chapter 15). The status flags (CF, PF, AF, ZF, SF, OF) are
one renamed register.
