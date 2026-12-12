# 9. The string instructions

MOVS, CMPS, STOS, LODS, SCAS, INS and OUTS, with and without REP, are the
string sequencer's (`string_sequencer.sv`). The first decoder describes the
instruction (`string_t`: its operation, element size, repeat prefix, segment,
DF, its address and the next instruction's). The sequencer gives its
micro-ops, four a clock, while the front end holds the instruction. Its job
is to match the Pentium Pro's string clocks, including its fast strings,
without a loop branch per element.

## 9.1 Batches: no loop branch

A REP string's length is ECX, which is not known at decode. The P6's
microcode reads ECX first, and so does HPro. A REP string starts with a
**setup** micro-op (a SYSTEM micro-op on an integer port). The setup reads
ECX, ESI and EDI and makes the **batch** (`string_batch_t`):
- at most 4,096 elements;
- whether ECX has more beyond them;
- whether MOVS or STOS may move eight bytes a pair.

It also moves ECX past the batch. The integer port that executes the setup
passes the batch back to the sequencer, which waits for it. The sequencer
then gives exactly that many elements: no element needs a branch to say
whether another follows. A batch whose ECX has more is followed by another
setup.

## 9.2 Elements

MOVS, STOS, LODS, INS and OUTS address element i at the pointer plus i times
the size (minus, with DF set), then move ESI and EDI once for the whole
batch:

| string | micro-ops an element |
|---|---|
| MOVS | 3: the load into the temporary, the store address, the store data |
| STOS | 2: the store address and data |
| LODS | 1: the load, merged into eAX |
| INS | 3: IN into the temporary, the store |
| OUTS | 2: the load, then OUT |

SCAS and CMPS compare, and REPE or REPNE may stop at any element. So each
element moves its own pointers: SCAS takes 3 micro-ops, CMPS 5 (the loads,
the compare into the flags). With REP each element also decrements ECX and
carries a Jcc on ZF to the next instruction, except in the last element.
That **exit** is marked `exits`: when it is taken, it ends the instruction
there, and what follows is flushed.

## 9.3 Fast strings: eight bytes a pair

A batch may go eight bytes at a time when:
- DF is clear;
- the pointers are aligned by 8;
- for MOVS, its two pointers are not the same.

MOVS then uses two micro-ops for eight bytes: a store address, and a *copy
load* whose eight bytes go straight to that store (size 3: chapter 12). STOS
uses its store address and data, with eAX repeated. The elements left over go
one at a time.

## 9.4 Predicting the batch

A loop running the same REP string would pay the setup's round trip each
time. So the sequencer keeps the batch a REP's setup last gave, by the
instruction's address (8 entries). When the last two agreed, and ECX had no
more, it gives that batch at once, with no wait. The first micro-op is then
a **check** in place of the setup. The check makes the batch as the setup
would and compares it with the one predicted (carried in its immediate):
- if they agree, it moves ECX as the setup would;
- if not, it keeps ECX and redirects to the instruction itself. That ends
  nothing: the instruction runs again with a setup, and the prediction is
  forgotten.

The front end also tracks ECX, ESI and EDI after a `mov r, imm32`, until
another instruction writes them (`known`). What they tell is predicted first.

## 9.5 Without REP, and the instruction after

Without REP an instruction is one element with its pointers' moves. It takes
one clock when the micro-ops fit; MOVS and CMPS take two, as the P6's
microcode does. A batched element of up to four micro-ops comes whole in a
clock, as many as fit. A stepping one of more comes over two clocks.

The last clock gives three micro-ops at most when the next instruction goes
with it (`followed`), so the aligner's rule of four a clock holds.

## 9.6 Clocks

Every string row of the latency check meets the Pentium Pro's, for example:
- 8 MOVSD in 17 clocks;
- REP MOVSD of 256 in 138 against the P6's 243;
- REP STOSD of 256 in 128 against 190;
- REPNE SCASD of 8 in 18 against 23.
