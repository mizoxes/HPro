# 3. The design rules

HSoC learned, from two earlier designs that met their clock target block by
block but not as a whole, that the signals that stall and redirect a pipeline
are its slowest paths. HPro keeps HSoC's rules and adds the ones an
out-of-order core needs (spec §3).

## 3.1 Timing

1. **The whole core is the timing judge from the first module.** The loops
   that matter in an out-of-order core:
   - wakeup and select (a one-clock loop, so dependent one-clock operations
     run back to back);
   - rename's dependence checks;
   - retirement;
   - a load's speculative wakeup;
   - the flush.
2. **Decisions are registered.** A stage's hold, a structure's stall, a miss,
   a fault or a mispredict comes from flops and acts in the next clock.
   Nothing is decided in the clock it is found.
3. **One user per port per clock, decided a clock ahead.** Where two users
   need an array in the same clock, the array gets another port; there is no
   arbitration on the fly. The register-like arrays (the ROB, the queues'
   micro-ops) are RAMs with a copy per write and read port pair. The
   micro-op queue, whose ports are many, is flops in banks (chapter 8).

## 3.2 Correctness

4. **Side effects only from retirement.** Nothing a squashed micro-op does
   can be seen:
   - stores are written after they retire;
   - an uncached read, I/O and a locked read go out only from the oldest
     instruction.
5. **Precise state.** An instruction that faults leaves the registers as they
   were. Stores before the fault stay (HSoC's D84).
6. **Every shared port has an owner**, set when a request is accepted and
   cleared when it completes or is abandoned. Every block is tested against a
   bus that answers late, backs off (BOFF#) and retries.
7. **No logic hidden from synthesis**, and no undriven wire.
8. **The language's meaning, not one tool's.** Every net is declared before
   its first use, and no size cast narrows a signed value where its sign
   counts (an index, a signed compare or extension): `2'(i - int'(n))` keeps
   its operand's signedness, so 2 and 3 read as -2 and -1. Verilator read
   such an index's bits unsigned and Vivado, rightly, dropped the registers
   no in-range index selects: the board's first hang
   (docs/notes/board_hang.md). A RAM's words are plain vectors, never
   structs, which Vivado builds as flops.

## 3.3 Method

8. **Measure before building.** Every structure's size comes from the
   performance model and its area from the FPGA tools.
9. **One mechanism per problem, no patches.** A rule that works only because
   of an incidental fact (a RAM's size, paging being off, one test's layout)
   is a bug. A fix that adds a special case is rejected for one that removes
   the cause.
10. **Code well designed, well named, minimal and easy to study** (D11):
    - one module per file with one job;
    - shared types in `hpro_pkg`;
    - descriptive names;
    - a header comment that lets a reader new to the design follow the module.

    A stale comment is a bug.
11. **FPGA-aware, not FPGA-specific.** Block RAMs and DSP multipliers sit
    behind small wrappers (`rtl/lib/`), so the FO4 flow and every FPGA tool
    build the same design.

## 3.4 One pattern worth naming

Several mechanisms in HPro keep some state *in program order*, carried with
the micro-ops, so that a restart at any instruction can put it back exactly:
- the front end's state carried with every micro-op (chapter 7): gshare's
  history, the return stack's top, DF, and the code lines' tail;
- the store-queue position a load carries, which says which stores are older
  than it;
- the ROB tag, whose wrap bit says whether it still names its result.

When a mechanism needs to undo part of its state on a restart, this is the
first design to try. It is exact by construction, and it needs no search.
