#!/usr/bin/env python3
"""hasm_check.py: HASM (tools/hasm) against the GNU assembler, an independent reference.

usage: hasm_check.py HASM CORPUS WORK_DIR [TEST.asm TEST_GAS.S]...

Every line of CORPUS (tests/hasm/corpus.txt: one instruction, the same text in both assemblers' syntax) is
assembled by HASM and by GNU as (Intel syntax, 32 bits): the bytes must be the same. Then each test pair, a
program written once in MASM's forms (macros, REPT, IF, variables; sections) and once in GNU as's, must
give the same image (the code at 0, the data at 10000h). The files are written in WORK_DIR under fixed
names."""
import os, subprocess, sys


def run(command):
    """Runs a command; returns its error text, or None if it succeeded."""
    done = subprocess.run(command, capture_output=True, text=True)
    return None if done.returncode == 0 else (done.stderr or done.stdout).strip()


def read_bytes(path):
    with open(path, "rb") as f:
        return f.read()


def hasm_bytes(hasm, source_path, work):
    """The image HASM makes of a source file, or its error text."""
    binary = os.path.join(work, "hasm.bin")
    error = run([hasm, source_path, "-o", binary])
    return error if error is not None else read_bytes(binary)


def gas_bytes(source_path, work):
    """The image GNU as and ld (the code at 0, the data at 10000h) make of a source file."""
    obj, elf, binary = (os.path.join(work, name) for name in ("gas.o", "gas.elf", "gas.bin"))
    error = (run(["as", "--32", "-o", obj, source_path])
             or run(["ld", "-m", "elf_i386", "-Ttext", "0", "-Tdata", "0x10000", "-e", "0", "-o", elf, obj])
             or run(["objcopy", "-O", "binary", "-j", ".text", "-j", ".data", elf, binary]))
    return error if error is not None else read_bytes(binary)


def compare(what, ours, theirs):
    """Prints a difference between the two assemblers' results; returns 1 for one, else 0."""
    if isinstance(ours, bytes) and isinstance(theirs, bytes) and ours == theirs:
        return 0
    print("hasm_check: %s" % what)
    print("    HASM:   %s" % (ours.hex(" ") if isinstance(ours, bytes) else ours))
    print("    GNU as: %s" % (theirs.hex(" ") if isinstance(theirs, bytes) else theirs))
    return 1


def main():
    hasm, corpus, work = sys.argv[1:4]
    pairs = list(zip(sys.argv[4::2], sys.argv[5::2]))
    os.makedirs(work, exist_ok=True)
    line_asm, line_gas = os.path.join(work, "line.asm"), os.path.join(work, "line.s")
    lines = [line.strip() for line in open(corpus) if line.strip()]
    bad = 0
    for line in lines:
        with open(line_asm, "w") as f:
            f.write(line + "\n")
        with open(line_gas, "w") as f:
            f.write(".intel_syntax noprefix\n.code32\n" + line + "\n")
        bad += compare(line, hasm_bytes(hasm, line_asm, work), gas_bytes(line_gas, work))
    for ours, theirs in pairs:
        bad += compare("the test pair %s, %s" % (ours, theirs), hasm_bytes(hasm, ours, work), gas_bytes(theirs, work))
    if bad:
        sys.exit("hasm_check: %d of %d differ from GNU as" % (bad, len(lines) + len(pairs)))
    print("hasm_check: %d instruction lines and %d test programs give GNU as's bytes" % (len(lines), len(pairs)))


main()
