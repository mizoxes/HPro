# HPro: build, test and measurement (docs/spec.md §6-7)
#
# Builds go into build/ (never /tmp: it is a shared RAM disk). One heavy job
# at a time on this machine (Verilator, Yosys/ABC); the suite as six checks at
# once, each Verilator build on one thread,
#   make -j6 -O test VERILATOR_JOBS=1
# (each check writes only its own files; the benches they share are targets,
# built once).

BUILD := build
# a Verilator build's compile jobs
VERILATOR_JOBS ?= 4
# its C++ compiles cached (verilated.mk's OBJCACHE): a build of sources already
# compiled, as a rerun's, takes seconds
export OBJCACHE ?= ccache
# the random checks' parts: each mode's or stage's seeds dealt into CORE_PARTS
# targets (part p the seeds p, p + CORE_PARTS, ...), so that make -j balances
# them; a part's target its mode's or stage's name and .p (core_random_reg.1)
CORE_PARTS ?= 4
CORE_PART_NUMBERS = $(shell seq 1 $(CORE_PARTS))
# a part's seeds, of the target name $(1) (MODE.p)
part_seeds = $$(seq $(subst .,,$(suffix $(1))) $(CORE_PARTS) $(CORE_SEEDS))

.PHONY: all test clean
all: test
test: host_check model_programs model_random_system hasm_check perf_test core_random core_random_system core_system core_interrupts core_lock core_string core_predict core_smc core_x87 core_x87_convert core_x87_adder core_x87_flow core_x87_integer core_x87_load_integer core_x87_multiplier core_x87_divider core_x87_exponent core_x87_bcd core_x87_transcendental core_directed first_light board_timer board_nic board_ps2 l2_cache
clean:
	rm -rf $(BUILD)

# ---- the architectural model (model/, HSoC's, D1) ----
MODEL_SOURCES := $(wildcard model/*.c)
MODEL_HEADERS := $(wildcard model/*.h)
MODEL_CFLAGS  := -std=gnu11 -O2 -Wall -Wextra -Werror

# the model linked as a C library (the tracer and, later, the testbenches)
MODEL_OBJECTS := $(MODEL_SOURCES:model/%.c=$(BUILD)/model/%.o)
$(BUILD)/model/%.o: model/%.c $(MODEL_HEADERS)
	@mkdir -p $(dir $@)
	gcc $(MODEL_CFLAGS) -c $< -o $@
$(BUILD)/model/libmodel.a: $(MODEL_OBJECTS)
	ar rcs $@ $^

# host_check: what each instruction computes, against the host processor
# (a 32-bit program: gcc -m32 needs gcc-multilib). SEED and COUNT pick the run.
SEED  ?= 1
COUNT ?= 100000
$(BUILD)/host_check: $(MODEL_SOURCES) $(MODEL_HEADERS) tests/host_check/check.c tests/host_check/native.S
	@mkdir -p $(BUILD)
	gcc -m32 $(MODEL_CFLAGS) -no-pie -o $@ $(MODEL_SOURCES) tests/host_check/check.c tests/host_check/native.S
.PHONY: host_check
host_check: $(BUILD)/host_check
	@$< $(SEED) $(COUNT)

# ---- HASM, the assembler (tools/hasm: MASM syntax, flat binaries; strict C89) ----
$(BUILD)/hasm: $(wildcard tools/hasm/*.c) $(wildcard tools/hasm/*.h)
	@mkdir -p $(BUILD)
	gcc -std=c89 -pedantic -Wall -Wextra -Werror -O2 -o $@ tools/hasm/*.c
# hasm_check: HASM against the GNU assembler, byte for byte, on the corpus and the macro, section and
# address programs
.PHONY: hasm_check
hasm_check: $(BUILD)/hasm
	@python3 tools/hasm_check.py $(BUILD)/hasm tests/hasm/corpus.txt $(BUILD)/hasm_check \
	  tests/hasm/macros.asm tests/hasm/macros_gas.S tests/hasm/sections.asm tests/hasm/sections_gas.S \
	  tests/hasm/addresses.asm tests/hasm/addresses_gas.S

# ---- self-checking test programs on the model (tests/programs, with testlib.inc) ----
PROGRAMS := system paging paging_data paging_code int_soft int_fault tf_shadow tf_steps debug debug_more
$(BUILD)/run: tests/run/run.c $(MODEL_SOURCES) $(MODEL_HEADERS)
	@mkdir -p $(BUILD)
	gcc $(MODEL_CFLAGS) -o $@ tests/run/run.c $(MODEL_SOURCES)
$(BUILD)/programs/%.bin: tests/programs/%.asm tests/programs/testlib.inc $(BUILD)/hasm
	@mkdir -p $(BUILD)/programs
	$(BUILD)/hasm $< -o $@ -l $(BUILD)/programs/$*.lst -m $(BUILD)/programs/$*.map
.PHONY: model_programs
model_programs: $(BUILD)/run $(PROGRAMS:%=$(BUILD)/programs/%.bin)
	@for p in $(PROGRAMS); do $(BUILD)/run $(BUILD)/programs/$$p.bin || exit 1; done

# random system programs (tools/random_system.py) on the model, each stage A-E
SYS_SEEDS  ?= 50
SYS_LENGTH ?= 200
SYS_STAGES ?= A B C D E
.PHONY: model_random_system
model_random_system: $(BUILD)/run $(BUILD)/hasm
	@mkdir -p $(BUILD)/random_system
	@for stage in $(SYS_STAGES); do for s in $$(seq 1 $(SYS_SEEDS)); do \
	  python3 tools/random_system.py $$s $(SYS_LENGTH) $$stage > $(BUILD)/random_system/p.asm && \
	  $(BUILD)/hasm $(BUILD)/random_system/p.asm -I tests/programs -o $(BUILD)/random_system/p.bin > /dev/null && \
	  $(BUILD)/run $(BUILD)/random_system/p.bin > $(BUILD)/random_system/out.txt && \
	  grep -q passed $(BUILD)/random_system/out.txt \
	  || { echo "stage $$stage seed $$s:"; cat $(BUILD)/random_system/out.txt; exit 1; }; \
	done; done; echo "model_random_system: $(SYS_SEEDS) programs of $(SYS_LENGTH) instructions pass in each stage ($(SYS_STAGES))"

# ---- timing (tools/timing.sh: Yosys/ABC, osu035, D4) ----
# the yardstick: a registered 32-bit adder, about 10.4 FO4 (at the default target of 20)
.PHONY: yardstick
yardstick:
	@tools/timing.sh $(BUILD)/timing ref_adder rtl/yardstick/ref_adder.sv
	@tools/area.sh $(BUILD)/area ref_adder rtl/yardstick/ref_adder.sv | tail -1

# ---- Quake 1 (tests/quake: the port written for hcpu, the C-only software renderer; D12) ----
# id Software's GPL source at a pinned commit and the shareware quake106.zip (MD5 checked), both fetched
# into build/ (QUAKE_URL may name a local clone). The binary is byte for byte the one HSoC measured
# (QUAKE_MD5). Memory map: the program at 0, the argument line at 013FF000h, the pak at 01400000h.
QUAKE_URL      ?= https://github.com/id-Software/Quake.git
QUAKE_COMMIT   := bf4ac424ce754894ac8f1dae6a3981954bc9852d
QUAKE_DATA_URL := https://archive.org/download/Quake_802/quake106.zip
QUAKE_DATA_MD5 := 8cee4d03ee092909fdb6a4f84f0c1357
QUAKE_MD5      := bfc89c2a4eae13a7dbc31d3d44474132
QUAKE_DIR      := $(BUILD)/quake/src/WinQuake
QUAKE_FILES    := cl_demo cl_input cl_main cl_parse cl_tent chase cmd common console crc cvar draw d_edge d_fill \
                  d_init d_modech d_part d_polyse d_scan d_sky d_sprite d_surf d_vars d_zpoint host host_cmd keys \
                  menu mathlib model net_loop net_main net_vcr nonintel pr_cmds pr_edict pr_exec r_aclip r_alias \
                  r_bsp r_light r_draw r_efrag r_edge r_misc r_main r_sky r_sprite r_surf r_part r_vars screen \
                  sbar sv_main sv_phys sv_move sv_user zone view wad world cd_null in_null snd_null net_none
QUAKE_PORT     := tests/quake/qstart.S tests/quake/qlibc.c tests/quake/sys_board.c tests/quake/vid_board.c
# (the C-only renderer: quakedef.h sets id386 for any __i386__ build, so it is undefined; -fcommon for old
# C's common symbols; SOURCE_DATE_EPOCH fixes __DATE__ and __TIME__, which Quake prints, at the original
# build's, so the binary is reproducible)
QUAKE_CC       := SOURCE_DATE_EPOCH=1796422228 gcc -m32 -march=i486 -O2 -std=gnu89 -ffreestanding -fno-pic -fno-pie -fno-stack-protector \
                  -fcf-protection=none -fno-asynchronous-unwind-tables -w -fno-strict-aliasing -fcommon -nostdinc \
                  -isystem $(shell gcc -print-file-name=include) -Itests/quake/include -I$(QUAKE_DIR) -U__i386__
$(QUAKE_DIR)/quakedef.h:
	git clone -q $(QUAKE_URL) $(BUILD)/quake/src
	git -C $(BUILD)/quake/src checkout -q $(QUAKE_COMMIT)
$(BUILD)/unlha: tools/unlha/unlha.c
	@mkdir -p $(BUILD)
	gcc -std=c89 -pedantic -Wall -Wextra -Werror -O2 $< -o $@
$(BUILD)/quake/id1/pak0.pak: $(BUILD)/unlha
	@mkdir -p $(BUILD)/quake/dl $(BUILD)/quake/id1
	test -f $(BUILD)/quake/dl/quake106.zip || curl -sSfL -o $(BUILD)/quake/dl/quake106.zip $(QUAKE_DATA_URL)
	echo "$(QUAKE_DATA_MD5)  $(BUILD)/quake/dl/quake106.zip" | md5sum -c --quiet
	unzip -o -q $(BUILD)/quake/dl/quake106.zip resource.1 -d $(BUILD)/quake/dl
	$(BUILD)/unlha $(BUILD)/quake/dl/resource.1 $(BUILD)/quake id1/pak0.pak
$(BUILD)/quake/obj/%.o: $(QUAKE_DIR)/quakedef.h
	@mkdir -p $(BUILD)/quake/obj
	$(QUAKE_CC) -c $(QUAKE_DIR)/$*.c -o $@
$(BUILD)/quake/quake.bin: $(QUAKE_FILES:%=$(BUILD)/quake/obj/%.o) $(QUAKE_PORT) tests/quake/quake.ld \
                          $(wildcard tests/quake/include/*.h)
	$(QUAKE_CC) -nostdlib -static -Wl,-m,elf_i386 -Wl,-T,tests/quake/quake.ld -Wl,--build-id=none \
	  -Wl,--no-warn-rwx-segments -o $(BUILD)/quake/quake.elf $(QUAKE_PORT) $(QUAKE_FILES:%=$(BUILD)/quake/obj/%.o)
	objcopy -O binary $(BUILD)/quake/quake.elf $@
	objdump -d $(BUILD)/quake/quake.elf > $(BUILD)/quake/quake.lst
	@echo "$(QUAKE_MD5)  $@" | md5sum -c --quiet || echo "quake.bin: not the binary HSoC measured (compiler or source changed)"
# the argument line: QUAKE_FRAMES timedemo frames of demo1 (80: HSoC's measurement, frames 5-80 counted)
QUAKE_FRAMES ?= 80
$(BUILD)/quake/args.txt: FORCE
	@mkdir -p $(BUILD)/quake
	@printf '%s\0' "quake -frames $(QUAKE_FRAMES) +timedemo demo1" > $@.new
	@cmp -s $@.new $@ 2>/dev/null && rm $@.new || mv $@.new $@
.PHONY: FORCE quake_files
FORCE:
quake_files: $(BUILD)/quake/quake.bin $(BUILD)/quake/id1/pak0.pak $(BUILD)/quake/args.txt

# Quake timed by the board's HIT (sys_board.c's QUAKE_REAL_TIME): for the board, not D12's binary (its time, and
# so its frames, differ run to run); build/quake_real_time then holds what tools/quake_board.tcl loads
$(BUILD)/quake_real_time/quake.bin: $(QUAKE_FILES:%=$(BUILD)/quake/obj/%.o) $(QUAKE_PORT) tests/quake/quake.ld \
                                    $(wildcard tests/quake/include/*.h)
	@mkdir -p $(@D)
	$(QUAKE_CC) -DQUAKE_REAL_TIME=1 -nostdlib -static -Wl,-m,elf_i386 -Wl,-T,tests/quake/quake.ld \
	  -Wl,--build-id=none -Wl,--no-warn-rwx-segments -o $(BUILD)/quake_real_time/quake.elf $(QUAKE_PORT) \
	  $(QUAKE_FILES:%=$(BUILD)/quake/obj/%.o)
	objcopy -O binary $(BUILD)/quake_real_time/quake.elf $@
.PHONY: quake_real_time
quake_real_time: $(BUILD)/quake_real_time/quake.bin quake_files
	ln -sfn ../quake/id1 $(BUILD)/quake_real_time/id1
	ln -sf ../quake/args.txt $(BUILD)/quake_real_time/args.txt

# Quake with id's x86 assembly (id386): measured apart, not D12's binary. The same C files and port with
# __i386__ kept, plus id's renderer and math assembly as the Linux build has it (sys_dosa.s for the FPU
# control words; no snd_mixa.s: the port's sound is snd_null)
QUAKE_ASM_FILES := d_draw d_draw16 d_parta d_polysa d_scana d_spr8 d_varsa math r_aclipa r_aliasa r_drawa \
                   r_edgea r_varsa surf8 surf16 worlda sys_dosa
QUAKE_ASM_CC    := $(filter-out -U__i386__,$(QUAKE_CC))
QUAKE_ASM_OBJS  := $(QUAKE_FILES:%=$(BUILD)/quake_asm/obj/%.o) $(QUAKE_ASM_FILES:%=$(BUILD)/quake_asm/obj/%.o)
$(QUAKE_FILES:%=$(BUILD)/quake_asm/obj/%.o): $(BUILD)/quake_asm/obj/%.o: $(QUAKE_DIR)/quakedef.h
	@mkdir -p $(dir $@)
	$(QUAKE_ASM_CC) -c $(QUAKE_DIR)/$*.c -o $@
$(QUAKE_ASM_FILES:%=$(BUILD)/quake_asm/obj/%.o): $(BUILD)/quake_asm/obj/%.o: $(QUAKE_DIR)/quakedef.h
	@mkdir -p $(dir $@)
	$(QUAKE_ASM_CC) -DELF -x assembler-with-cpp -c $(QUAKE_DIR)/$*.s -o $@
$(BUILD)/quake_asm/quake.bin: $(QUAKE_ASM_OBJS) $(QUAKE_PORT) tests/quake/quake.ld $(wildcard tests/quake/include/*.h)
	$(QUAKE_ASM_CC) -nostdlib -static -Wl,-m,elf_i386 -Wl,-T,tests/quake/quake.ld -Wl,--build-id=none \
	  -Wl,--no-warn-rwx-segments -o $(BUILD)/quake_asm/quake.elf $(QUAKE_PORT) $(QUAKE_ASM_OBJS)
	objcopy -O binary $(BUILD)/quake_asm/quake.elf $@
	objdump -d $(BUILD)/quake_asm/quake.elf > $(BUILD)/quake_asm/quake.lst

# ---- Quake's instruction trace (tools/trace: the model alone, for the performance model) ----
# build/quake/trace.bin (about 15 bytes an instruction) and build/quake/trace.log (the console, then each
# frame's instruction count)
$(BUILD)/qtrace: tools/trace/qtrace.c tools/trace/trace.h $(BUILD)/model/libmodel.a
	gcc $(MODEL_CFLAGS) -o $@ tools/trace/qtrace.c $(BUILD)/model/libmodel.a
.PHONY: quake_trace
quake_trace: $(BUILD)/qtrace quake_files
	$(BUILD)/qtrace $(BUILD)/quake/quake.bin $(BUILD)/quake/id1/pak0.pak $(BUILD)/quake/args.txt \
	  $(BUILD)/quake/trace.bin > $(BUILD)/quake/trace.log 2>&1
	@tail -3 $(BUILD)/quake/trace.log
.PHONY: quake_asm_trace
quake_asm_trace: $(BUILD)/qtrace $(BUILD)/quake_asm/quake.bin $(BUILD)/quake/id1/pak0.pak $(BUILD)/quake/args.txt
	$(BUILD)/qtrace $(BUILD)/quake_asm/quake.bin $(BUILD)/quake/id1/pak0.pak $(BUILD)/quake/args.txt \
	  $(BUILD)/quake_asm/trace.bin > $(BUILD)/quake_asm/trace.log 2>&1
	@tail -3 $(BUILD)/quake_asm/trace.log
# the assembly build timed by the board's HIT, as quake_real_time: build/quake_asm_real_time
$(BUILD)/quake_asm_real_time/quake.bin: $(QUAKE_ASM_OBJS) $(QUAKE_PORT) tests/quake/quake.ld \
                                        $(wildcard tests/quake/include/*.h)
	@mkdir -p $(@D)
	$(QUAKE_ASM_CC) -DQUAKE_REAL_TIME=1 -nostdlib -static -Wl,-m,elf_i386 -Wl,-T,tests/quake/quake.ld \
	  -Wl,--build-id=none -Wl,--no-warn-rwx-segments -o $(BUILD)/quake_asm_real_time/quake.elf $(QUAKE_PORT) \
	  $(QUAKE_ASM_OBJS)
	objcopy -O binary $(BUILD)/quake_asm_real_time/quake.elf $@
.PHONY: quake_asm_real_time
quake_asm_real_time: $(BUILD)/quake_asm_real_time/quake.bin quake_files
	ln -sfn ../quake/id1 $(BUILD)/quake_asm_real_time/id1
	ln -sf ../quake/args.txt $(BUILD)/quake_asm_real_time/args.txt
# the assembly build timed by the HIT and streaming each frame on the board's network (tests/quake/net_board.c):
# build/quake_stream; its argument line none, so Quake plays its demos in a loop, in real time, until stopped (the
# live view tools/quake_stream.py shows)
$(BUILD)/quake_stream/quake.bin: $(QUAKE_ASM_OBJS) $(QUAKE_PORT) tests/quake/net_board.c tests/quake/quake.ld \
                                 $(wildcard tests/quake/include/*.h)
	@mkdir -p $(@D)
	$(QUAKE_ASM_CC) -DQUAKE_REAL_TIME=1 -DQUAKE_STREAM=1 -nostdlib -static -Wl,-m,elf_i386 -Wl,-T,tests/quake/quake.ld \
	  -Wl,--build-id=none -Wl,--no-warn-rwx-segments -o $(BUILD)/quake_stream/quake.elf $(QUAKE_PORT) \
	  tests/quake/net_board.c $(QUAKE_ASM_OBJS)
	objcopy -O binary $(BUILD)/quake_stream/quake.elf $@
.PHONY: quake_stream
quake_stream: $(BUILD)/quake_stream/quake.bin quake_files
	ln -sfn ../quake/id1 $(BUILD)/quake_stream/id1
	printf '%s\0' quake > $(BUILD)/quake_stream/args.txt
# the assembly build timed by the HIT with the board's keyboard and mouse (tests/quake/in_board.c in place of id's
# in_null.c), its argument line none (the demos until a key brings the menu): Quake to play from the laptop, the
# relay streaming the display (tools/relay/relay.c) and tools/quake_stream.py showing it; build/quake_play
QUAKE_PLAY_OBJS := $(filter-out %/in_null.o,$(QUAKE_ASM_OBJS))
$(BUILD)/quake_play/quake.bin: $(QUAKE_PLAY_OBJS) $(QUAKE_PORT) tests/quake/in_board.c tests/quake/quake.ld \
                               $(wildcard tests/quake/include/*.h)
	@mkdir -p $(@D)
	$(QUAKE_ASM_CC) -DQUAKE_REAL_TIME=1 -DQUAKE_INPUT=1 -nostdlib -static -Wl,-m,elf_i386 \
	  -Wl,-T,tests/quake/quake.ld -Wl,--build-id=none -Wl,--no-warn-rwx-segments -o $(BUILD)/quake_play/quake.elf \
	  $(QUAKE_PORT) tests/quake/in_board.c $(QUAKE_PLAY_OBJS)
	objcopy -O binary $(BUILD)/quake_play/quake.elf $@
.PHONY: quake_play
quake_play: $(BUILD)/quake_play/quake.bin quake_files
	ln -sfn ../quake/id1 $(BUILD)/quake_play/id1
	printf '%s\0' quake > $(BUILD)/quake_play/args.txt

# ---- the core alone against the model (tb/core; step 4's milestones, docs/notes/step4_plan.md) ----
# core_random: CORE_SEEDS random programs in each of the milestones' modes so far, each run to its `jmp $`
# on a bus whose waits, bursts and BOFF# its seed chooses
CORE_PACKAGES := rtl/core/hpro_pkg.sv rtl/core/line_pkg.sv
CORE_LIBRARY := rtl/lib/block_ram.sv rtl/lib/multiplier.sv rtl/lib/multiport_ram.sv
CORE_SOURCES := $(CORE_PACKAGES) $(filter-out $(CORE_PACKAGES),$(wildcard rtl/core/*.sv)) $(CORE_LIBRARY)
CORE_SEEDS   ?= 200
CORE_MODES   ?= reg memory cache io full fastx87 x87
$(BUILD)/core_tb/Vcore: $(CORE_SOURCES) rtl/core/predecode.svh rtl/core/x87_tables.svh tb/core/tb.cpp tb/core/bus_slave.h \
                        tb/core/external_events.h \
                        tb/core/x87_truth.h $(BUILD)/model/libmodel.a
	verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
	  -Irtl/core --top-module core -Mdir $(BUILD)/core_tb $(CORE_SOURCES) tb/core/tb.cpp $(abspath $(BUILD)/model/libmodel.a) \
	  -LDFLAGS -lquadmath
# (a target a mode's part, core_random_reg.1 and so on, so that make -j runs them at once)
CORE_RANDOM_RUNS := $(foreach m,$(CORE_MODES),$(CORE_PART_NUMBERS:%=core_random_$(m).%))
.PHONY: core_random $(CORE_RANDOM_RUNS)
core_random: $(CORE_RANDOM_RUNS)
	@echo "core_random: $(CORE_SEEDS) programs passed in each mode ($(CORE_MODES))"
$(CORE_RANDOM_RUNS): core_random_%: $(BUILD)/core_tb/Vcore $(BUILD)/hasm
	@mkdir -p $(BUILD)/core_random/$*
	@for s in $(call part_seeds,$*); do \
	  python3 tools/random_program.py $$s 300 $(basename $*) > $(BUILD)/core_random/$*/p.asm && \
	  $(BUILD)/hasm $(BUILD)/core_random/$*/p.asm -o $(BUILD)/core_random/$*/p.bin && \
	  $(BUILD)/core_tb/Vcore $(BUILD)/core_random/$*/p.bin $$s > /dev/null || \
	    { echo "core_random: $(basename $*) seed $$s failed"; exit 1; }; \
	done
# first_light: the FPGA's test board in simulation (rtl/bringup, tb/bringup), its host side driven as the
# board's JTAG drives it: FIRST_LIGHT_SEEDS programs a mode, each run uncached (memory compared too) and cached
# against the model's end (tools/first_light.py; on the board: tools/first_light.sh and first_light.tcl)
FIRST_LIGHT_SEEDS ?= 10
BRINGUP_SOURCES := $(CORE_SOURCES) rtl/bringup/test_board.sv rtl/bringup/test_system.sv
$(BUILD)/first_light/sim/Vtest_system: $(BRINGUP_SOURCES) rtl/core/predecode.svh rtl/core/x87_tables.svh tb/bringup/tb.cpp
	@mkdir -p $(@D)
	verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
	  -Irtl/core --top-module test_system -Mdir $(BUILD)/first_light/sim $(BRINGUP_SOURCES) tb/bringup/tb.cpp
.PHONY: first_light
first_light: $(BUILD)/first_light/sim/Vtest_system $(BUILD)/hasm
	@python3 tools/first_light.py prepare $(BUILD)/first_light/runs $(FIRST_LIGHT_SEEDS) > /dev/null
	@for d in $(BUILD)/first_light/runs/*/; do [ -f $$d/state.txt ] || continue; \
	  $(BUILD)/first_light/sim/Vtest_system $$d/program.bin $$d > /dev/null && \
	  $(BUILD)/first_light/sim/Vtest_system $$d/program.bin $$d cached > /dev/null || { echo "first_light: $$d"; exit 1; }; \
	done; echo "first_light: the test board's runs end as the model's"
# ---- Quake on the core (tb/quake, M7a): from reset to frame QUAKE_CORE_FRAMES, beside the model, each frame's
# screen written as build/quake_core/screen_NNN.ppm. Not in `test` (hours: about 40,000 clocks a second).
QUAKE_CORE_FRAMES ?= 80
$(BUILD)/quake_core/Vcore: $(CORE_SOURCES) rtl/core/predecode.svh rtl/core/x87_tables.svh tb/quake/tb.cpp \
                           tb/core/bus_slave.h $(BUILD)/model/libmodel.a
	verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
	  -Irtl/core --top-module core -Mdir $(BUILD)/quake_core $(CORE_SOURCES) tb/quake/tb.cpp \
	  $(abspath $(BUILD)/model/libmodel.a) -LDFLAGS -lquadmath
.PHONY: quake_core
quake_core: $(BUILD)/quake_core/Vcore quake_files
	$(BUILD)/quake_core/Vcore $(BUILD)/quake/quake.bin $(BUILD)/quake/id1/pak0.pak $(BUILD)/quake/args.txt \
	  $(QUAKE_CORE_FRAMES) $(BUILD)/quake_core/screen
# quake_core_paged (M6e): the same under paging, as HSoC runs it on its board: its tests/board/quake_paged.asm
# (read, never written) put before Quake's start by its tools/quake_paged.py (A and D clear, the hunk and the
# malloc area on shuffled frames); QUAKE_PAGED_FRAMES frames, the screens as build/quake_core/paged_NNN.ppm
QUAKE_PAGED_FRAMES ?= 5
.PHONY: quake_core_paged
quake_core_paged: $(BUILD)/quake_core/Vcore quake_files $(BUILD)/hasm
	$(BUILD)/hasm $(HSOC)/tests/board/quake_paged.asm -o $(BUILD)/quake_core/paged_start.bin
	python3 $(HSOC)/tools/quake_paged.py $(BUILD)/quake/quake.bin $(BUILD)/quake_core/paged_start.bin \
	  $(BUILD)/quake_core/quake_paged.bin
	$(BUILD)/quake_core/Vcore $(BUILD)/quake_core/quake_paged.bin $(BUILD)/quake/id1/pak0.pak \
	  $(BUILD)/quake/args.txt $(QUAKE_PAGED_FRAMES) $(BUILD)/quake_core/paged
# quake_core_asm and quake_core_asm_paged: the same two runs of the build with id's assembly (QUAKE_ASM_FILES),
# QUAKE_CORE_FRAMES frames each, the screens as build/quake_core/asm_NNN.ppm and asm_paged_NNN.ppm
.PHONY: quake_core_asm quake_core_asm_paged
quake_core_asm: $(BUILD)/quake_core/Vcore $(BUILD)/quake_asm/quake.bin quake_files
	$(BUILD)/quake_core/Vcore $(BUILD)/quake_asm/quake.bin $(BUILD)/quake/id1/pak0.pak $(BUILD)/quake/args.txt \
	  $(QUAKE_CORE_FRAMES) $(BUILD)/quake_core/asm
quake_core_asm_paged: $(BUILD)/quake_core/Vcore $(BUILD)/quake_asm/quake.bin quake_files $(BUILD)/hasm
	$(BUILD)/hasm $(HSOC)/tests/board/quake_paged.asm -o $(BUILD)/quake_core/paged_start.bin
	python3 $(HSOC)/tools/quake_paged.py $(BUILD)/quake_asm/quake.bin $(BUILD)/quake_core/paged_start.bin \
	  $(BUILD)/quake_core/quake_asm_paged.bin
	$(BUILD)/quake_core/Vcore $(BUILD)/quake_core/quake_asm_paged.bin $(BUILD)/quake/id1/pak0.pak \
	  $(BUILD)/quake/args.txt $(QUAKE_CORE_FRAMES) $(BUILD)/quake_core/asm_paged

# ---- the Quake board in simulation (tb/quake_board, M7b): the core on rtl/bringup/quake_board.sv, a C++ DDR4
# answering QUAKE_DDR_LATENCY clocks after each address, stopped at QUAKE_BOARD_FRAME and its screen read through
# the host port, against tb/quake's (make quake_core first, to that frame or past it). Not in `test` (hours).
QUAKE_BOARD_FRAME ?= 2
QUAKE_DDR_LATENCY ?= 30
QUAKE_BOARD_SOURCES := $(CORE_SOURCES) rtl/lib/ultra_ram.sv rtl/chipset/hic.sv rtl/chipset/hit.sv rtl/chipset/nic.sv \
                       rtl/chipset/kbc.sv rtl/chipset/ps2_device.sv rtl/chipset/dc.sv \
                       rtl/bringup/l2_cache.sv rtl/bringup/quake_board.sv rtl/bringup/quake_system.sv
$(BUILD)/quake_board/Vquake_system: $(QUAKE_BOARD_SOURCES) rtl/core/predecode.svh rtl/core/x87_tables.svh \
                                    tb/quake_board/tb.cpp
	verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
	  -Irtl/core --top-module quake_system -Mdir $(BUILD)/quake_board $(QUAKE_BOARD_SOURCES) tb/quake_board/tb.cpp
.PHONY: quake_board_sim
quake_board_sim: $(BUILD)/quake_board/Vquake_system quake_files
	$(BUILD)/quake_board/Vquake_system $(BUILD)/quake/quake.bin $(BUILD)/quake/id1/pak0.pak $(BUILD)/quake/args.txt \
	  $(QUAKE_BOARD_FRAME) $(QUAKE_DDR_LATENCY) $(BUILD)/quake_board/screen $(BUILD)/quake_core/screen

# l2_cache: the board's L2 (rtl/bringup/l2_cache.sv, M7c) alone, at 64 sets a way, three seeds (in `test`)
$(BUILD)/l2_cache/Vl2_cache: rtl/lib/ultra_ram.sv rtl/bringup/l2_cache.sv tb/l2_cache/tb.cpp
	verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -GSETS=64 --top-module l2_cache \
	  -Mdir $(BUILD)/l2_cache rtl/lib/ultra_ram.sv rtl/bringup/l2_cache.sv tb/l2_cache/tb.cpp
.PHONY: l2_cache
l2_cache: $(BUILD)/l2_cache/Vl2_cache
	for seed in 1 2 3; do $< $$seed || exit 1; done

# board_timer: tests/board/timer.S on the same bench, the HIT's interrupts through the HIC timed (in `test`)
$(BUILD)/board/timer.bin: tests/board/timer.S
	@mkdir -p $(@D)
	gcc -m32 -nostdlib -static -Wl,-m,elf_i386 -Wl,-Ttext=0 -Wl,--build-id=none -o $(BUILD)/board/timer.elf $<
	objcopy -O binary $(BUILD)/board/timer.elf $@
.PHONY: board_timer
board_timer: $(BUILD)/quake_board/Vquake_system $(BUILD)/board/timer.bin
	$(BUILD)/quake_board/Vquake_system $(BUILD)/board/timer.bin /dev/null /dev/null 1 $(QUAKE_DDR_LATENCY) \
	  $(BUILD)/board/timer.screen -
# board_nic: tests/board/nic.S on the same bench, the bench the relay: the NIC's frames echoed through its rings,
# its interrupt through the HIC (in `test`)
$(BUILD)/board/nic.bin: tests/board/nic.S
	@mkdir -p $(@D)
	gcc -m32 -nostdlib -static -Wl,-m,elf_i386 -Wl,-Ttext=0 -Wl,--build-id=none -o $(BUILD)/board/nic.elf $<
	objcopy -O binary $(BUILD)/board/nic.elf $@
.PHONY: board_nic
board_nic: $(BUILD)/quake_board/Vquake_system $(BUILD)/board/nic.bin
	$(BUILD)/quake_board/Vquake_system $(BUILD)/board/nic.bin /dev/null /dev/null 1 $(QUAKE_DDR_LATENCY) \
	  $(BUILD)/board/nic.screen - relay
# board_ps2: tests/board/ps2.S on the same bench, the bench the relay's keyboard and mouse: HSoC's controllers
# and the PS/2 devices on their wires, the answers and the pushed bytes by interrupt (in `test`)
$(BUILD)/board/ps2.bin: tests/board/ps2.S
	@mkdir -p $(@D)
	gcc -m32 -nostdlib -static -Wl,-m,elf_i386 -Wl,-Ttext=0 -Wl,--build-id=none -o $(BUILD)/board/ps2.elf $<
	objcopy -O binary $(BUILD)/board/ps2.elf $@
.PHONY: board_ps2
board_ps2: $(BUILD)/quake_board/Vquake_system $(BUILD)/board/ps2.bin
	$(BUILD)/quake_board/Vquake_system $(BUILD)/board/ps2.bin /dev/null /dev/null 1 $(QUAKE_DDR_LATENCY) \
	  $(BUILD)/board/ps2.screen - ps2

# core_random_system: CORE_SEEDS of HSoC's random system programs (its tools/random_system.py, read, never
# written) in each stage the milestones have reached (M6a: A; M6b: B; M6c: C; M6d: D, with HLTs and the random
# events of HPRO_IRQ; M6e: E, paging), each run to its end; and in the stages from C with its breakpoints and
# single-stepping (M6f: `debug`)
CORE_SYSTEM_STAGES ?= A B C D E
CORE_DEBUG_STAGES ?= C D E
# (a target a stage's part, core_random_system_A.1 and so on, and a debug stage's, core_random_system_debug_C.1
# and so on)
CORE_SYSTEM_PARTS := $(foreach t,$(CORE_SYSTEM_STAGES),$(CORE_PART_NUMBERS:%=core_random_system_$(t).%))
CORE_DEBUG_PARTS := $(foreach t,$(CORE_DEBUG_STAGES),$(CORE_PART_NUMBERS:%=core_random_system_debug_$(t).%))
CORE_SYSTEM_RUNS := $(CORE_SYSTEM_PARTS) $(CORE_DEBUG_PARTS)
.PHONY: core_random_system $(CORE_SYSTEM_RUNS)
core_random_system: $(CORE_SYSTEM_RUNS)
	@echo "core_random_system: $(CORE_SEEDS) programs passed in each stage ($(CORE_SYSTEM_STAGES)), and with debug in \
	$(CORE_DEBUG_STAGES)"
# a stage's part's runs: its programs (the stage $(1), `debug` or none in $(2)) in $(BUILD)/core_random_system/$(3),
# the part's name (STAGE.p)
random_system_runs = mkdir -p $(BUILD)/core_random_system/$(3) && \
	cp $(HSOC)/tests/programs/testlib.inc $(BUILD)/core_random_system/$(3)/ && \
	for s in $(call part_seeds,$(3)); do \
	  python3 $(HSOC)/tools/random_system.py $$s 300 $(1) $(if $(filter D,$(1)),hlt) $(2) \
	    > $(BUILD)/core_random_system/$(3)/p.asm && \
	  $(BUILD)/hasm $(BUILD)/core_random_system/$(3)/p.asm -o $(BUILD)/core_random_system/$(3)/p.bin > /dev/null && \
	  HPRO_VERDICT=1 env $(if $(filter D,$(1)),HPRO_IRQ=$$s) $(BUILD)/core_tb/Vcore \
	    $(BUILD)/core_random_system/$(3)/p.bin $$s > /dev/null || \
	    { echo "core_random_system: stage $(1) seed $$s $(if $(2),with debug )failed"; exit 1; }; \
	done
$(CORE_SYSTEM_PARTS): core_random_system_%: $(BUILD)/core_tb/Vcore $(BUILD)/hasm
	@$(call random_system_runs,$(basename $*),,$*)
$(CORE_DEBUG_PARTS): core_random_system_debug_%: $(BUILD)/core_tb/Vcore $(BUILD)/hasm
	@$(call random_system_runs,$(basename $*),debug,debug_$*)
# core_system: tb/core/cpuid.asm (every leaf), tb/core/rdtsc_wrap.asm with the counter started at each of
# the 40 values below a wrap of its low half; tb/core/system_flags.asm, tb/core/system_registers.asm,
# tb/core/write_back.asm (M6a), tb/core/segments.asm, tb/core/far_transfers.asm and tb/core/protection.asm
# (M6b), tb/core/events.asm, tb/core/faults.asm, tb/core/descriptors.asm, tb/core/code_limit.asm,
# tb/core/string_faults.asm, tb/core/multiple_stores.asm, tb/core/image_loads.asm, tb/core/rings.asm,
# tb/core/cpl_checks.asm and tb/core/frames.asm (M6c, through HSoC's testlib), and HSoC's own int_soft.asm,
# system.asm, int_fault.asm (its end a shutdown), paging.asm and paging_data.asm, with tb/core/frame_pages.asm
# (M6e), and its debug programs (M6f: debug.asm, debug_more.asm, tf_steps.asm, tf_shadow.asm, paging_code.asm,
# tests/cpu's bp_cross_store.asm), on 8 buses
.PHONY: core_system
core_system: $(BUILD)/core_tb/Vcore $(BUILD)/hasm
	@mkdir -p $(BUILD)/core_system
	@$(BUILD)/hasm tb/core/cpuid.asm -o $(BUILD)/core_system/cpuid.bin
	@$(BUILD)/core_tb/Vcore $(BUILD)/core_system/cpuid.bin > /dev/null || { echo "core_system: CPUID failed"; exit 1; }
	@$(BUILD)/hasm tb/core/rdtsc_wrap.asm -o $(BUILD)/core_system/rdtsc_wrap.bin
	@for d in $$(seq 1 40); do \
	  $(BUILD)/core_tb/Vcore $(BUILD)/core_system/rdtsc_wrap.bin 0 $$((0x100000000 - d)) > /dev/null || \
	    { echo "core_system: RDTSC with the counter at 2^32 - $$d failed"; exit 1; }; \
	done
	@for p in system_flags system_registers write_back segments far_transfers protection events faults descriptors code_limit string_faults multiple_stores image_loads rings cpl_checks frames $(HSOC)/tests/programs/int_soft $(HSOC)/tests/programs/system $(HSOC)/tests/programs/int_fault $(HSOC)/tests/programs/paging $(HSOC)/tests/programs/paging_data frame_pages $(HSOC)/tests/programs/debug $(HSOC)/tests/programs/debug_more $(HSOC)/tests/programs/tf_steps $(HSOC)/tests/programs/tf_shadow $(HSOC)/tests/programs/paging_code $(HSOC)/tests/cpu/bp_cross_store; do \
	  source=$$( [ -f $$p.asm ] && echo $$p.asm || echo tb/core/$$p.asm ); p=$$(basename $$p); \
	  $(BUILD)/hasm $$source -I $(HSOC)/tests/programs -o $(BUILD)/core_system/$$p.bin && \
	  for s in 0 1 2 3 4 5 6 7; do HPRO_VERDICT=1 $(BUILD)/core_tb/Vcore $(BUILD)/core_system/$$p.bin $$s > /dev/null || \
	    { echo "core_system: $$p failed on bus seed $$s"; exit 1; }; \
	done; done; echo "core_system: CPUID passed; RDTSC passed at the 40 counters below a wrap; system_flags, \
	system_registers, write_back, segments, far_transfers, protection, events, faults, descriptors, code_limit, \
	string_faults, multiple_stores, image_loads, rings, cpl_checks, frames, int_soft, system, int_fault, paging, \
	paging_data, frame_pages, debug, debug_more, tf_steps, tf_shadow, paging_code and bp_cross_store on 8 buses"
# core_interrupts (M6d): tb/core/interrupts.asm (through HSoC's testlib) and HSoC's directed programs that ask
# for their own events (tests/cpu: sti_rep_irq, ext_converted), on 8 buses
.PHONY: core_interrupts
core_interrupts: $(BUILD)/core_tb/Vcore $(BUILD)/hasm
	@mkdir -p $(BUILD)/core_interrupts
	@for p in interrupts $(HSOC)/tests/cpu/sti_rep_irq $(HSOC)/tests/cpu/ext_converted $(HSOC)/tests/cpu/tlb_miss_irq; do \
	  source=$$( [ -f $$p.asm ] && echo $$p.asm || echo tb/core/$$p.asm ); p=$$(basename $$p); \
	  $(BUILD)/hasm $$source -I $(HSOC)/tests/programs -o $(BUILD)/core_interrupts/$$p.bin && \
	  for s in 0 1 2 3 4 5 6 7; do HPRO_VERDICT=1 $(BUILD)/core_tb/Vcore $(BUILD)/core_interrupts/$$p.bin $$s > /dev/null || \
	    { echo "core_interrupts: $$p failed on bus seed $$s"; exit 1; }; \
	done; done; echo "core_interrupts: interrupts, sti_rep_irq, ext_converted and tlb_miss_irq on 8 buses"
# core_lock: tb/core/lock.asm (the locked forms on lines held and not, crossing, uncached) on 16 buses
.PHONY: core_lock
core_lock: $(BUILD)/core_tb/Vcore $(BUILD)/hasm
	@mkdir -p $(BUILD)/core_lock
	@$(BUILD)/hasm tb/core/lock.asm -o $(BUILD)/core_lock/lock.bin
	@for s in $$(seq 0 15); do \
	  $(BUILD)/core_tb/Vcore $(BUILD)/core_lock/lock.bin $$s > /dev/null || { echo "core_lock: bus seed $$s failed"; exit 1; }; \
	done; echo "core_lock: the locked forms passed on 16 buses"
# core_string: tb/core/string.asm (every string instruction and repeat, DF both ways, a batch boundary) on 8 buses
.PHONY: core_string
core_string: $(BUILD)/core_tb/Vcore $(BUILD)/hasm
	@mkdir -p $(BUILD)/core_string
	@$(BUILD)/hasm tb/core/string.asm -o $(BUILD)/core_string/string.bin
	@for s in $$(seq 0 7); do \
	  $(BUILD)/core_tb/Vcore $(BUILD)/core_string/string.bin $$s > /dev/null || { echo "core_string: bus seed $$s failed"; exit 1; }; \
	done; echo "core_string: the string instructions passed on 8 buses"
# core_predict: tb/core/predict.asm (branch prediction's wrong turns: hidden jumps, carried turns, changed
# targets, an overflowed return stack) on 8 buses
.PHONY: core_predict
core_predict: $(BUILD)/core_tb/Vcore $(BUILD)/hasm
	@mkdir -p $(BUILD)/core_predict
	@$(BUILD)/hasm tb/core/predict.asm -o $(BUILD)/core_predict/predict.bin
	@for s in $$(seq 0 7); do \
	  $(BUILD)/core_tb/Vcore $(BUILD)/core_predict/predict.bin $$s > /dev/null || { echo "core_predict: bus seed $$s failed"; exit 1; }; \
	done; echo "core_predict: the predictor's wrong turns passed on 8 buses"
# core_smc: tb/core/smc.asm (stores into code in flight: a late address, behind stores that miss, code written
# into data lines, the string instructions writing code) on 8 buses
.PHONY: core_smc
core_smc: $(BUILD)/core_tb/Vcore $(BUILD)/hasm
	@mkdir -p $(BUILD)/core_smc
	@$(BUILD)/hasm tb/core/smc.asm -o $(BUILD)/core_smc/smc.bin
	@for s in $$(seq 0 7); do \
	  $(BUILD)/core_tb/Vcore $(BUILD)/core_smc/smc.bin $$s > /dev/null || { echo "core_smc: bus seed $$s failed"; exit 1; }; \
	done; echo "core_smc: stores into code in flight passed on 8 buses"
# core_x87: tb/core/x87_*.asm (M5, the x87: each step's instructions against the model) on 8 buses
.PHONY: core_x87
core_x87: $(BUILD)/core_tb/Vcore $(BUILD)/hasm
	@mkdir -p $(BUILD)/core_x87
	@for p in tb/core/x87_*.asm; do \
	  $(BUILD)/hasm $$p -o $(BUILD)/core_x87/p.bin && \
	  for s in $$(seq 0 7); do \
	    $(BUILD)/core_tb/Vcore $(BUILD)/core_x87/p.bin $$s > /dev/null || { echo "core_x87: $$p bus seed $$s failed"; exit 1; }; \
	  done; \
	done; echo "core_x87: the x87 programs passed on 8 buses"
X87_ROUNDING := rtl/core/x87_normalize.sv rtl/core/x87_round.sv   # (the multiplier's, the divider's, the transcendentals')
# core_x87_convert: x87_store_convert.sv against the host's x87 on a million values (tb/core/x87_store_convert.cpp)
.PHONY: core_x87_convert
core_x87_convert: rtl/core/x87_store_convert.sv rtl/core/hpro_pkg.sv tb/core/x87_store_convert.cpp
	@verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
	  --top-module x87_store_convert -Mdir $(BUILD)/core_x87_convert rtl/core/hpro_pkg.sv \
	  rtl/core/x87_store_convert.sv tb/core/x87_store_convert.cpp > $(BUILD)/core_x87_convert.log 2>&1 \
	  || { cat $(BUILD)/core_x87_convert.log; exit 1; }
	@$(BUILD)/core_x87_convert/Vx87_store_convert 1000000 > $(BUILD)/core_x87_convert.out; status=$$?; \
	  sed 's/^/core_x87_convert: /' $(BUILD)/core_x87_convert.out; exit $$status
# core_x87_multiplier: x87_multiplier.sv (combinational) against the host's x87 on a million operand pairs
# (tb/core/x87_multiplier.cpp)
.PHONY: core_x87_multiplier
core_x87_multiplier: rtl/core/x87_multiplier.sv $(X87_ROUNDING) rtl/core/hpro_pkg.sv tb/core/x87_multiplier.cpp
	@verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
	  --top-module x87_multiplier -GPIPELINED=0 -Mdir $(BUILD)/core_x87_multiplier rtl/core/hpro_pkg.sv \
	  rtl/core/x87_multiplier.sv $(X87_ROUNDING) tb/core/x87_multiplier.cpp > $(BUILD)/core_x87_multiplier.log 2>&1 \
	  || { cat $(BUILD)/core_x87_multiplier.log; exit 1; }
	@$(BUILD)/core_x87_multiplier/Vx87_multiplier 1000000 > $(BUILD)/core_x87_multiplier.out; status=$$?; \
	  sed 's/^/core_x87_multiplier: /' $(BUILD)/core_x87_multiplier.out; exit $$status
# core_x87_divider: x87_divider.sv against the host's x87 on a million divides and roots (tb/core/x87_divider.cpp)
.PHONY: core_x87_divider
core_x87_divider: rtl/core/x87_divider.sv $(X87_ROUNDING) rtl/core/hpro_pkg.sv tb/core/x87_divider_bench.sv \
                  tb/core/x87_divider.cpp
	@verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
	  --top-module x87_divider_bench -Mdir $(BUILD)/core_x87_divider rtl/core/hpro_pkg.sv \
	  rtl/core/x87_divider.sv $(X87_ROUNDING) tb/core/x87_divider_bench.sv tb/core/x87_divider.cpp \
	  > $(BUILD)/core_x87_divider.log 2>&1 \
	  || { cat $(BUILD)/core_x87_divider.log; exit 1; }
	@$(BUILD)/core_x87_divider/Vx87_divider_bench 1000000 > $(BUILD)/core_x87_divider.out; status=$$?; \
	  sed 's/^/core_x87_divider: /' $(BUILD)/core_x87_divider.out; exit $$status
# core_x87_transcendental: x87_transcendental.sv against the host's x87 on a million transcendentals, within an
# ulp, and against the truth (quadmath) rounded by RC (tb/core/x87_transcendental.cpp); its tables are what
# tools/x87_tables.c writes
.PHONY: core_x87_transcendental x87_tables
x87_tables:
	@mkdir -p $(BUILD)
	@gcc -O1 -Wall -o $(BUILD)/x87_tables tools/x87_tables.c -lquadmath
	@$(BUILD)/x87_tables | cmp -s - rtl/core/x87_tables.svh \
	  || { echo "x87_tables: rtl/core/x87_tables.svh is not what tools/x87_tables.c writes"; exit 1; }
X87_TRANSCENDENTAL := rtl/core/x87_transcendental.sv rtl/core/x87_trigonometric.sv rtl/core/x87_arctangent.sv \
                      rtl/core/x87_exponential.sv rtl/core/x87_logarithm.sv rtl/core/x87_fixed_multiply.sv \
                      $(X87_ROUNDING)
core_x87_transcendental: x87_tables $(X87_TRANSCENDENTAL) rtl/core/hpro_pkg.sv tb/core/x87_transcendental_bench.sv \
                         tb/core/x87_transcendental.cpp tb/core/x87_operands.h tb/core/x87_truth.h
	@verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Irtl/core \
	  --top-module x87_transcendental_bench -Mdir $(BUILD)/core_x87_transcendental rtl/core/hpro_pkg.sv \
	  $(X87_TRANSCENDENTAL) tb/core/x87_transcendental_bench.sv tb/core/x87_transcendental.cpp -LDFLAGS -lquadmath \
	  > $(BUILD)/core_x87_transcendental.log 2>&1 || { cat $(BUILD)/core_x87_transcendental.log; exit 1; }
	@$(BUILD)/core_x87_transcendental/Vx87_transcendental_bench 1000000 > $(BUILD)/core_x87_transcendental.out; status=$$?; \
	  sed 's/^/core_x87_transcendental: /' $(BUILD)/core_x87_transcendental.out; exit $$status
# core_x87_bcd: x87_bcd.sv against the host's x87 on a million FBLD and FBSTP (tb/core/x87_bcd.cpp)
.PHONY: core_x87_bcd
core_x87_bcd: rtl/core/x87_bcd.sv rtl/core/x87_store_integer.sv rtl/core/hpro_pkg.sv tb/core/x87_bcd.cpp
	@verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
	  --top-module x87_bcd -Mdir $(BUILD)/core_x87_bcd rtl/core/hpro_pkg.sv \
	  rtl/core/x87_bcd.sv rtl/core/x87_store_integer.sv tb/core/x87_bcd.cpp > $(BUILD)/core_x87_bcd.log 2>&1 \
	  || { cat $(BUILD)/core_x87_bcd.log; exit 1; }
	@$(BUILD)/core_x87_bcd/Vx87_bcd 1000000 > $(BUILD)/core_x87_bcd.out; status=$$?; \
	  sed 's/^/core_x87_bcd: /' $(BUILD)/core_x87_bcd.out; exit $$status
# core_x87_integer: x87_store_integer.sv against the host's x87 on a million values (tb/core/x87_store_integer.cpp)
.PHONY: core_x87_integer
core_x87_integer: rtl/core/x87_store_integer.sv rtl/core/hpro_pkg.sv tb/core/x87_store_integer.cpp
	@verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
	  --top-module x87_store_integer -Mdir $(BUILD)/core_x87_integer rtl/core/hpro_pkg.sv \
	  rtl/core/x87_store_integer.sv tb/core/x87_store_integer.cpp > $(BUILD)/core_x87_integer.log 2>&1 \
	  || { cat $(BUILD)/core_x87_integer.log; exit 1; }
	@$(BUILD)/core_x87_integer/Vx87_store_integer 1000000 > $(BUILD)/core_x87_integer.out; status=$$?; \
	  sed 's/^/core_x87_integer: /' $(BUILD)/core_x87_integer.out; exit $$status
# core_x87_load_integer: x87_load_integer.sv against the host's x87 on a million integers
# (tb/core/x87_load_integer.cpp)
.PHONY: core_x87_load_integer
core_x87_load_integer: rtl/core/x87_load_integer.sv rtl/core/hpro_pkg.sv tb/core/x87_load_integer.cpp
	@verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
	  --top-module x87_load_integer -Mdir $(BUILD)/core_x87_load_integer rtl/core/hpro_pkg.sv \
	  rtl/core/x87_load_integer.sv tb/core/x87_load_integer.cpp > $(BUILD)/core_x87_load_integer.log 2>&1 \
	  || { cat $(BUILD)/core_x87_load_integer.log; exit 1; }
	@$(BUILD)/core_x87_load_integer/Vx87_load_integer 1000000 > $(BUILD)/core_x87_load_integer.out; status=$$?; \
	  sed 's/^/core_x87_load_integer: /' $(BUILD)/core_x87_load_integer.out; exit $$status
# core_x87_adder: x87_adder.sv (combinational) against the host's x87 on a million operand pairs (tb/core/x87_adder.cpp)
.PHONY: core_x87_adder
core_x87_adder: rtl/core/x87_adder.sv rtl/core/hpro_pkg.sv tb/core/x87_adder.cpp
	@verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
	  --top-module x87_adder -GPIPELINED=0 -Mdir $(BUILD)/core_x87_adder rtl/core/hpro_pkg.sv \
	  rtl/core/x87_adder.sv tb/core/x87_adder.cpp > $(BUILD)/core_x87_adder.log 2>&1 \
	  || { cat $(BUILD)/core_x87_adder.log; exit 1; }
	@$(BUILD)/core_x87_adder/Vx87_adder 1000000 > $(BUILD)/core_x87_adder.out; status=$$?; \
	  sed 's/^/core_x87_adder: /' $(BUILD)/core_x87_adder.out; exit $$status
# core_x87_flow: x87_flow.sv (the microcoded x87's fixed-point micro-ops) against a C model and the host's x87 on
# a million micro-ops, combinational and pipelined, and combinational the FPATAN, FSIN and FCOS flows on a million
# operands each against the host and the truth (tb/core/x87_flow.cpp)
.PHONY: core_x87_flow
core_x87_flow: rtl/core/x87_flow.sv rtl/core/x87_normalize.sv rtl/core/x87_round.sv rtl/core/hpro_pkg.sv \
               rtl/core/x87_tables.svh tb/core/x87_flow.cpp tb/core/x87_operands.h tb/core/x87_truth.h
	@mkdir -p $(BUILD)/core_x87_flow
	@for form in 0 1; do \
	  verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Irtl/core \
	    --top-module x87_flow "-GPIPELINED=1'b$$form" -Mdir $(BUILD)/core_x87_flow/$$form rtl/core/hpro_pkg.sv \
	    rtl/core/x87_normalize.sv rtl/core/x87_round.sv rtl/core/x87_flow.sv $(CURDIR)/tb/core/x87_flow.cpp -LDFLAGS -lquadmath \
	    > $(BUILD)/core_x87_flow.log 2>&1 || { cat $(BUILD)/core_x87_flow.log; exit 1; }; \
	done
	@{ $(BUILD)/core_x87_flow/0/Vx87_flow 1000000 rtl/core/x87_tables.svh \
	   && $(BUILD)/core_x87_flow/1/Vx87_flow 1000000 rtl/core/x87_tables.svh pipelined; } > $(BUILD)/core_x87_flow.out; \
	  status=$$?; sed 's/^/core_x87_flow: /' $(BUILD)/core_x87_flow.out; exit $$status
# core_x87_exponent: x87_exponent.sv (combinational) against the host's x87 on a million FRNDINT, FSCALE and
# FXTRACT (tb/core/x87_exponent.cpp)
.PHONY: core_x87_exponent
core_x87_exponent: rtl/core/x87_exponent.sv $(X87_ROUNDING) rtl/core/hpro_pkg.sv tb/core/x87_exponent.cpp
	@verilator --cc --exe --build -j $(VERILATOR_JOBS) -O2 -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
	  --top-module x87_exponent -GPIPELINED=0 -Mdir $(BUILD)/core_x87_exponent rtl/core/hpro_pkg.sv \
	  rtl/core/x87_exponent.sv $(X87_ROUNDING) tb/core/x87_exponent.cpp > $(BUILD)/core_x87_exponent.log 2>&1 \
	  || { cat $(BUILD)/core_x87_exponent.log; exit 1; }
	@$(BUILD)/core_x87_exponent/Vx87_exponent 1000000 > $(BUILD)/core_x87_exponent.out; status=$$?; \
	  sed 's/^/core_x87_exponent: /' $(BUILD)/core_x87_exponent.out; exit $$status
# core_directed: HSoC's directed programs, each against the model to its end (`jmp $` or HLT) on 4 buses: its
# tests/cpu ones and h86's (H86_REF's tests/programs, edited by HSoC's tests/h86/adapt.sed as HSoC's cpu_h86
# does; both trees read, never written), the x87's among them (M5d5); h86's DIRECTED_H86_SHUTDOWN run to the
# shutdown they end in (a fault with no handler: HSoC's H86_LOCKSTEP), in step with the model's. Still to come
# (M6g, step4_plan.md): x87_reserved and h86's fpu (#NM); the pins cache_disable and code_pcd check on HSoC's
# bench (PCD, PWT), which this one doesn't see. (tlb_miss_irq is core_interrupts'.)
HSOC ?= $(HOME)/HSoC
H86_REF ?= $(HOME)/hcore/ref/h86
DIRECTED_HSOC := fill_race flags_store io lock smc store_under_install x87 x87_images16 x87_pending x87_tininess \
                 call_far_m code_tlb_order cs_base cs_limit fresh_code near16 cross_fill fld_m64 cache_disable code_pcd
DIRECTED_H86  := agi alu atomic bits branch loop mdtime mem memstress misc shifts string \
                 cs far interrupts misspen nt paging seg segld stack segtime ud87img cache ucode
DIRECTED_H86_SHUTDOWN := muldiv ud ud87
.PHONY: core_directed
core_directed: $(BUILD)/core_tb/Vcore $(BUILD)/hasm
	@mkdir -p $(BUILD)/core_directed
	@cp $(H86_REF)/tests/programs/pm.inc $(BUILD)/core_directed/
	@for p in $(DIRECTED_HSOC); do $(BUILD)/hasm $(HSOC)/tests/cpu/$$p.asm -o $(BUILD)/core_directed/$$p.bin > /dev/null || exit 1; done
	@for p in $(DIRECTED_H86) $(DIRECTED_H86_SHUTDOWN); do \
	  sed -f $(HSOC)/tests/h86/adapt.sed $(H86_REF)/tests/programs/$$p.asm > $(BUILD)/core_directed/$$p.asm; \
	  $(BUILD)/hasm $(BUILD)/core_directed/$$p.asm -o $(BUILD)/core_directed/$$p.bin > /dev/null || exit 1; done
	@for p in $(DIRECTED_HSOC) $(DIRECTED_H86) $(DIRECTED_H86_SHUTDOWN); do for s in 0 1 2 3; do \
	  env $$(echo " $(DIRECTED_H86_SHUTDOWN) " | grep -q " $$p " && echo HPRO_TO_SHUTDOWN=1) \
	    $(BUILD)/core_tb/Vcore $(BUILD)/core_directed/$$p.bin $$s > /dev/null \
	    || { echo "core_directed: $$p failed on bus seed $$s"; exit 1; }; \
	done; done; echo "core_directed: $(words $(DIRECTED_HSOC) $(DIRECTED_H86) $(DIRECTED_H86_SHUTDOWN)) programs passed on 4 buses"
# core_fo4: the whole core in FO4 (spec §3 rule 1, D4): sv2v first (Yosys reads too little SystemVerilog; then
# tools/split_literals.py, as the x87's tables are numbers too long for Yosys's scanner), the
# block RAMs and the DSP multipliers as black boxes timed as flops (rtl/lib/fo4). ABC's figure is the authority;
# tools/paths.py lists the slow paths. (ABC's "constant-0 drivers added" are the read multiplexers' entries
# past the 12 of the micro-op and load queues: never read.)
SV2V ?= $(HOME)/tools/sv2v/sv2v-Linux/sv2v
.PHONY: core_fo4
core_fo4:
	@mkdir -p $(BUILD)/fo4
	@$(SV2V) -I rtl $(filter-out $(CORE_LIBRARY),$(CORE_SOURCES)) $(subst rtl/lib/,rtl/lib/fo4/,$(CORE_LIBRARY)) \
	  | python3 tools/split_literals.py > $(BUILD)/fo4/core.v
	@tools/timing.sh $(BUILD)/fo4 core $(BUILD)/fo4/core.v
	@python3 tools/paths.py $(BUILD)/fo4/core.json 4500 12 | head -13
# blocks_fo4: each block of the core in FO4, alone (D10's depth gate at every milestone, with Vivado's on the
# whole core: step4_plan.md, 2026-12-13): a block's own paths, its inputs arriving at the clock and its outputs
# due at it (a path from one block into another is Vivado's to time). Each entry is a block, then the core's
# values of the parameters where they aren't the module's own (an integer port with the shifter, one with the
# divider); tools/fo4_blocks.sh runs them, one after the other.
FO4_BLOCKS := front_end rename integer_queue memory_queue:ENTRIES=16 integer_port:SHIFTER=1 integer_port:DIVIDER=1 \
              load_port store_address_port store_data_port x87_queue x87_port store_queue load_queue code_cache \
              data_memory rob:READS=13,X87_READS=3
.PHONY: blocks_fo4
blocks_fo4:
	@mkdir -p $(BUILD)/fo4_blocks
	@$(SV2V) -I rtl $(filter-out $(CORE_LIBRARY),$(CORE_SOURCES)) $(subst rtl/lib/,rtl/lib/fo4/,$(CORE_LIBRARY)) \
	  | python3 tools/split_literals.py > $(BUILD)/fo4_blocks/core.v
	@tools/fo4_blocks.sh $(BUILD)/fo4_blocks $(FO4_BLOCKS)
# core_latency: each instruction's latency against the Pentium Pro's (D3, D21: tools/latency.py)
.PHONY: core_latency
core_latency: $(BUILD)/core_tb/Vcore $(BUILD)/hasm
	@mkdir -p $(BUILD)/core_latency
	@python3 tools/latency.py $(BUILD)/hasm $(BUILD)/core_tb/Vcore $(BUILD)/core_latency

# ---- the performance model (perf/, step 3: docs/notes/perf_model.md) ----
# perf: Quake's clocks a frame on a configured machine (PERF_ARGS: name=value settings);
# perf_check: the decoder against the trace's accesses and branch targets;
# perf_test: the timing engine on small loops worked out by hand (no trace needed)
PERF_COMMON := perf/decode.c perf/decode_x87.c
PERF_ENGINE := $(PERF_COMMON) perf/config.c perf/calendar.c perf/cache.c perf/predict.c perf/memory.c perf/core.c
PERF_SOURCES := $(PERF_ENGINE) perf/area.c perf/perf.c
PERF_HEADERS := $(wildcard perf/*.h) tools/trace/trace.h
PERF_CFLAGS := -std=c11 -O2 -Wall -Wextra -Werror
$(BUILD)/perf/perf: $(PERF_SOURCES) $(PERF_HEADERS)
	@mkdir -p $(dir $@)
	gcc $(PERF_CFLAGS) -o $@ $(PERF_SOURCES)
$(BUILD)/perf/check_decode: $(PERF_COMMON) perf/check_decode.c $(PERF_HEADERS)
	@mkdir -p $(dir $@)
	gcc $(PERF_CFLAGS) -o $@ $(PERF_COMMON) perf/check_decode.c
$(BUILD)/perf/test_core: $(PERF_ENGINE) perf/test_core.c $(PERF_HEADERS)
	@mkdir -p $(dir $@)
	gcc $(PERF_CFLAGS) -o $@ $(PERF_ENGINE) perf/test_core.c
.PHONY: perf perf_check perf_test
perf_test: $(BUILD)/perf/test_core
	@$<
perf: $(BUILD)/perf/perf
	$< $(BUILD)/quake/trace.bin $(PERF_ARGS)
perf_check: $(BUILD)/perf/check_decode
	$< $(BUILD)/quake/trace.bin
