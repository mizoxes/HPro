# 19. Verification

The question at every step is the same: does HPro do what HSoC's model does,
instruction by instruction, in every sequence, on every bus? Everything below
serves that, and `make test` runs it all. A milestone is green only when all
of it passes.

## 19.1 The model

HSoC's C model (`model/`, about 1,700 lines) runs one instruction, or
delivers one event, at a time. It knows nothing of clocks. It is itself
checked against the host processor (`make host_check`) and against programs
whose results are known (`make model_programs`, `make model_random_system`).
The performance model's decoder is checked against its traces (chapter 2).

## 19.2 The lockstep testbench

`tb/core/tb.cpp` runs the core (Verilator) beside the model. After each
clock that ends with a whole instruction retired, it compares:
- the instruction's address;
- the eight registers, the status flags, DF and ID.

The first difference stops the run with both sides printed.

**Memory.** The core reads code and data through the i486 bus, behind which
`bus_slave.h` keeps a copy of memory, and the model has its own: 16 MB each,
as HSoC's own bench has (its random system programs reach 600000h). The data
cache is write-back, so memory as the program sees it is the bus's plus the
bytes stored into lines still in the cache. The cache's write pipeline shows
the testbench what it stores and evicts (`cached`, `evicted`), so a dirty
byte lost when its line leaves is caught. At the end, the testbench lets
every store finish, then compares both memories and both I/O port spaces
(with external events the end is testlib's verdict, an OUT whose head access
waited for every store, so memory is compared at once, before an interrupt
taken after it can store).

**A fault's earlier stores.** An instruction that faults keeps the stores it
committed before the fault, as on x86 (17.3); the model's write log drops
them. So the testbench reads each store from the store queue as it retires,
keeps those of an instruction that has not ended, and at a fault (the flush)
gives them to the model before it steps the fault. A REP string's elements
are the model's own steps, so their stores are its own.

**The bus.** Each run's seed chooses the bus's behaviour: waits, RDY# or
BRDY#, KEN# (an uncacheable window on odd seeds) and BOFF#. Seed 0 is the
fastest bus. Programs run on 4 or 8 seeds each.

**RDTSC** is checked to be a sample of the core's counter taken since the
previous one, and the model is given the same value.

## 19.3 The programs

- **Random programs** (`tools/random_program.py`, `make core_random`). Each
  is run three times over, so the predictor meets trained branches with new
  data. The modes, each a superset of the last:
  - `reg`: register instructions;
  - `memory`: loads, stores, read-modify-writes, PUSH and POP, stores closely
    followed by overlapping loads;
  - `cache`: data spread over one cache set's tags so lines are evicted and
    refilled, stores meeting fills, accesses crossing lines, pointers loaded
    from missing lines and used at once (speculative wakeups that fail);
  - `io`: IN and OUT;
  - `full`: every integer instruction the decoders know, with prefixes,
    locked forms, strings with every prefix and direction;
  - `fastx87` and `x87`: a third of the body x87 instructions, the fast
    path's or all of them (chapter 18.8).

  `make test` runs hundreds in every mode.
- **Random system programs** (`tools/random_system.py`): HSoC's, staged
  A to E, for M6.
- **Directed programs**:
  - HSoC's `tests/cpu` (fill races, flags through stores, I/O, locks,
    self-modifying code, a store under an install, and its x87 programs);
  - h86's programs, judged by Intel's documents (ALU, bits, branches, loops,
    memory stress, shifts, strings, and more);
  - HPro's own `tb/core/*.asm`:
    - `predict.asm`: every wrong turn the predictor can take;
    - `string.asm`;
    - `lock.asm`;
    - `smc.asm`: self-modifying code in flight;
    - `cpuid.asm`, `rdtsc_wrap.asm`;
    - `x87_*.asm`: the x87's (chapter 18.8).

## 19.4 Mutants

Passing tests prove little unless the tests can fail. Each new mechanism is
checked by mutants, scripts that break it one way at a time and run the
tests (`build/*/mutants_*.sh`). Two examples:
- the predictor's 14 mutants (a jump a byte late, a carried block dropped, a
  flush keeping fetch's history, ...);
- self-modifying code's 14 (no invalidation, no turning away, a crossing
  store's second line, the list's head never moving, ...).

A surviving mutant means either a test is missing, which is then written, or
the mechanism costs only clocks. A mechanism that costs only clocks is
measured instead, and the reason it stays is recorded.

## 19.5 The latency check

`make core_latency` (chapter 2) is part of the regression. Any instruction
slower than the Pentium Pro fails it, as does a trained branch run that
flushes more than allowed.

## 19.6 On the board

The same programs run on the FPGA, far faster than in simulation. The core
sits on a test board, `rtl/bringup/test_board.sv`, which serves it exactly as
the testbench's bus slave does: block RAM for memory and the I/O ports, with
KEN# switched by the host. Its other side is an AXI4 slave. On the ZCU104
that slave is driven by Vivado's JTAG-to-AXI master (`tools/first_light.tcl`):
the host loads a program, runs it to its `jmp $`, and reads memory, the ports,
the registers and the flags back. `tools/first_light.py` then compares them
with the model's end. In simulation a C++ host drives the same slave
(`make first_light`), so the board's harness is itself tested before the
board runs it.

## 19.7 The method around it

- Every block is built in a small step, green before the next (D7).
- A bug found is reproduced as a test before it is fixed, then the fix is
  checked by the test and the regression.
- Commits are made only when everything is green.
