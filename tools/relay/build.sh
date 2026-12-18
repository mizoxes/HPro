#!/bin/sh
# build.sh OUT: tools/relay/relay.c as OUT/relay.bin, the image xsdb loads into the OCM at FFFC0000h. No linker:
# clang compiles the one file for the A53 (-mcmodel=tiny: every reference PC-relative and in .text, resolved by
# its assembler), and the object's .text is the image; any relocation left would be an address unresolved, so
# the build fails on one.
out=$(realpath -m "$1")
mkdir -p "$out"
clang-21 --target=aarch64-none-elf -mcpu=cortex-a53 -mcmodel=tiny -mstrict-align -ffreestanding -fno-builtin \
  -fno-pic -fno-stack-protector -fno-asynchronous-unwind-tables -fno-unwind-tables -O2 -Wall -Wextra -Werror \
  -c "$(dirname "$0")/relay.c" -o "$out/relay.o" || exit 1
if llvm-objdump-21 -r "$out/relay.o" | grep -q R_AARCH64; then
  echo "build.sh: relocations left in relay.o:"; llvm-objdump-21 -r "$out/relay.o"; exit 1
fi
llvm-objcopy-21 -O binary --only-section=.text "$out/relay.o" "$out/relay.bin" || exit 1
if llvm-objdump-21 -h "$out/relay.o" | awk '$2 ~ /^\.(data|bss|rodata)/ && strtonum("0x" $3) > 0' | grep -q .; then
  echo "build.sh: data outside .text in relay.o:"; llvm-objdump-21 -h "$out/relay.o"; exit 1
fi
echo "build.sh: $out/relay.bin ($(wc -c < "$out/relay.bin") bytes)"
