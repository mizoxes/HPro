# HPro: build, test and measurement (docs/spec.md §6-7)
#
# Builds go into build/ (never /tmp: it is a shared RAM disk). One heavy job
# at a time on this machine (Verilator, Yosys/ABC).

BUILD := build

.PHONY: all test clean
all: test
test: host_check model_programs model_random_system hasm_check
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
