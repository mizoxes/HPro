#!/usr/bin/env python3
"""first_light.py: the core's random programs run on the ZCU104 (step4_plan.md, first light) and compared
with the model's ends (tools/first_light/expect.c).

  prepare DIRECTORY COUNT [MODES]   makes COUNT programs a mode (default: reg memory io full fastx87), each with
                                    the model's end, and DIRECTORY/runs.list for tools/first_light.tcl (the
                                    programs the board can't compare left out, said why)
  compare DIRECTORY                 the board's dumps (DIRECTORY/*/board) against the model's: a line a program

The board: vivado -mode batch -source tools/first_light.tcl -tclargs URL first_light.bit DIRECTORY/runs.list
"""
import os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILD = os.path.join(ROOT, "build")
STATE = ["eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi", "flags"]

def words_of(path):
    data = open(path, "rb").read()
    return [int.from_bytes(data[k:k + 4], "little") for k in range(0, len(data), 4)]

def save_hex(path, words):
    with open(path, "w") as f:
        f.writelines("%08X\n" % w for w in words)

def load_hex(path):
    return [int(line, 16) for line in open(path) if line.strip()]

def state_of(path):
    return {name: int(value, 16) if name not in ("clocks", "instructions") else int(value)
            for name, value in (line.split() for line in open(path) if line.strip())}

def prepare(directory, count, modes):
    directory = os.path.abspath(directory)              # (the list's paths: Vivado runs elsewhere)
    expect = os.path.join(BUILD, "first_light", "expect")
    subprocess.run(["gcc", "-O2", "-o", expect, os.path.join(ROOT, "tools/first_light/expect.c")]
                   + [os.path.join(ROOT, "model", f) for f in sorted(os.listdir(os.path.join(ROOT, "model")))
                      if f.endswith(".c")], check=True)
    os.makedirs(directory, exist_ok=True)
    runs = []
    for mode in modes:
        for seed in range(1, count + 1):
            name = "%s_%d" % (mode, seed)
            run = os.path.join(directory, name)
            os.makedirs(run, exist_ok=True)
            source = subprocess.run([sys.executable, os.path.join(ROOT, "tools/random_program.py"), str(seed), "300",
                                     mode], check=True, capture_output=True, text=True).stdout
            open(os.path.join(run, "program.asm"), "w").write(source)
            subprocess.run([os.path.join(BUILD, "hasm"), os.path.join(run, "program.asm"), "-o",
                            os.path.join(run, "program.bin")], check=True, capture_output=True)
            ended = subprocess.run([expect, os.path.join(run, "program.bin"), run], capture_output=True, text=True)
            if ended.returncode == 3:
                print("left out: " + ended.stdout.strip())
                continue
            ended.check_returncode()
            image = words_of(os.path.join(run, "program.bin"))
            save_hex(os.path.join(run, "memory.hex"), image + [0] * (65536 - len(image)))
            ports = bytes((p * 37 + 11) & 0xFF for p in range(65536))
            save_hex(os.path.join(run, "ports.hex"), [int.from_bytes(ports[k:k + 4], "little")
                                                      for k in range(0, 65536, 4)])
            end = state_of(os.path.join(run, "state.txt"))["end"]
            runs.append("%s %s %08X 0 %s" % (os.path.join(run, "memory.hex"), os.path.join(run, "ports.hex"), end,
                                             os.path.join(run, "board")))
    open(os.path.join(directory, "runs.list"), "w").write("\n".join(runs) + "\n")
    print("%d runs in %s" % (len(runs), os.path.join(directory, "runs.list")))

def compare(directory):
    differing = 0
    for name in sorted(os.listdir(directory)):
        run = os.path.join(directory, name)
        if not os.path.isdir(os.path.join(run, "board")):
            continue
        want, got = state_of(os.path.join(run, "state.txt")), state_of(os.path.join(run, "board", "state.txt"))
        problems = ["status %X" % got["status"]] if got["status"] != 1 else []
        problems += ["%s %08X (the model's %08X)" % (r, got[r], want[r]) for r in STATE if got[r] != want[r]]
        for part, words in (("memory", words_of(os.path.join(run, "memory.bin"))),
                            ("ports", words_of(os.path.join(run, "ports.bin")))):
            board = os.path.join(run, "board", part + ".hex")
            if os.path.exists(board):
                problems += ["%s %05X %08X (the model's %08X)" % (part, 4 * k, b, w)
                             for k, (b, w) in enumerate(zip(load_hex(board), words)) if b != w][:4]
        differing += bool(problems)
        print("%-14s %s" % (name, "; ".join(problems) if problems else
                            "as the model's, %d clocks, %d instructions" % (got["clocks"], got["instructions"])))
    return differing

if __name__ == "__main__":
    if len(sys.argv) >= 4 and sys.argv[1] == "prepare":
        prepare(sys.argv[2], int(sys.argv[3]), sys.argv[4:] or ["reg", "memory", "io", "full", "fastx87"])
    elif len(sys.argv) == 3 and sys.argv[1] == "compare":
        sys.exit(1 if compare(sys.argv[2]) else 0)
    else:
        sys.exit(__doc__)
