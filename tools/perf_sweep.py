#!/usr/bin/env python3
"""perf_sweep.py: one-parameter-at-a-time studies with the performance model.

Each sweep varies one setting over a list of values, the others held at the
base machine (the model's defaults plus --base settings). Prints a row per
run: the setting, the clocks a frame over frames 5-80, the change against the
base, and the model's estimated ALMs. Runs one at a time (one heavy job on
this machine).

usage: perf_sweep.py [--base "name=value ..."] name=v1,v2,... [name=v1,v2,... ...]
       a sweep may tie settings together: rob_entries=24,32:scheduler_entries=12,16
"""
import argparse
import re
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent

PERF = REPO / "build" / "perf" / "perf"
TRACE = REPO / "build" / "quake" / "trace.bin"


def run(settings):
    """the model's clocks a frame and estimated ALMs for a list of name=value settings"""
    output = subprocess.run([str(PERF), str(TRACE), *settings], check=True, capture_output=True, text=True).stdout
    clocks = int(re.search(r"^(\d+) clocks a frame", output, re.M).group(1))
    alms = re.search(r"^about (\d+) ALMs", output, re.M)
    return clocks, int(alms.group(1)) if alms else 0


def sweep_runs(sweep):
    """the settings of each run of one sweep: name=v1,v2[:name=v1,v2 ...], the lists stepped together"""
    columns = [part.split("=", 1) for part in sweep.split(":")]
    lengths = {len(values.split(",")) for _, values in columns}
    if len(lengths) != 1:
        sys.exit(f"perf_sweep: the tied lists in {sweep} differ in length")
    return [[f"{name}={values.split(',')[k]}" for name, values in columns] for k in range(lengths.pop())]


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--base", default="", help="settings every run shares")
    parser.add_argument("sweeps", nargs="+")
    arguments = parser.parse_args()
    base = arguments.base.split()
    base_clocks, base_alms = run(base)
    print(f"{'base ' + ' '.join(base):46} {base_clocks:>9} clocks a frame  {base_alms:>6} ALMs", flush=True)
    for sweep in arguments.sweeps:
        for settings in sweep_runs(sweep):
            clocks, alms = run(base + settings)
            print(f"  {' '.join(settings):44} {clocks:>9} {100 * (clocks / base_clocks - 1):+6.1f}%  "
                  f"{alms:>6} ALMs ({alms - base_alms:+d})", flush=True)


if __name__ == "__main__":
    main()
