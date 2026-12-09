#!/usr/bin/env python3
"""paths.py: every slow path of a mapped design, by the registers it joins.

usage: paths.py NETLIST.json [CAP_PS [COUNT]]

ABC prints only the slowest path. This reads the mapped netlist that
tools/timing.sh writes and the cell library's delay tables, computes each
net's arrival time (the table delay for the net's load and the input slew,
the slower of rise and fall, no wires: ABC's assumptions), and lists the
registers whose input arrives after CAP_PS, each with the register its
slowest path starts from. Its times run within a few percent of ABC's;
ABC's figure is the authority.
"""
import json, os, re, sys
from collections import defaultdict

LIBERTY = os.path.expanduser("~/tools/osu/osu035_stdcells.lib")

def block(text, start):
    """the text between the brace at or after start and its match"""
    i = text.index("{", start) + 1
    depth, j = 1, i
    while depth:
        depth += {"{": 1, "}": -1}.get(text[j], 0)
        j += 1
    return text[i:j - 1]

def table(body, name):
    m = re.search(name + r"\s*\(\w+\)\s*\{", body)
    if not m:
        return None
    t = block(body, m.start())
    found = [re.search(k + r'\s*\(\s*"([^"]*)"', t) for k in ("index_1", "index_2")]
    if not all(found):
        return None   # (a one-dimensional table: no combinational arc uses one)
    axis = [[float(x) for x in f.group(1).split(",")] for f in found]
    rows = [[float(x) for x in r.split(",")] for r in re.findall(r'"([^"]*)"', t.split("values")[1])]
    return axis, rows

def liberty(path):
    text, cells = open(path).read(), {}
    for m in re.finditer(r"\bcell\s*\(\s*(\w+)\s*\)", text):
        body, caps, arcs, out = block(text, m.end()), {}, defaultdict(list), None
        for p in re.finditer(r"\bpin\s*\(\s*(\w+)\s*\)", body):
            pb = block(body, p.end())
            if "direction : input" in pb:
                caps[p.group(1)] = float(re.search(r"\bcapacitance\s*:\s*([\d.]+)", pb).group(1))
            elif "direction : output" in pb:
                out = p.group(1)
                for t in re.finditer(r"timing\s*\(\s*\)", pb):
                    tb = block(pb, t.end())
                    rel = re.search(r'related_pin\s*:\s*"(\w+)"', tb)
                    tabs = {k: table(tb, k) for k in ("cell_rise", "cell_fall", "rise_transition", "fall_transition")}
                    if rel and all(tabs.values()):
                        arcs[rel.group(1)].append(tabs)
        cells[m.group(1)] = (caps, out, arcs)
    return cells

def lookup(tab, load, slew):
    """bilinear in (load: index_1, slew: index_2), extrapolated past the ends"""
    (xs, ys), v = tab
    def at(axis, x):
        k = 0
        while k < len(axis) - 2 and x > axis[k + 1]:
            k += 1
        return k, (x - axis[k]) / (axis[k + 1] - axis[k])
    i, fx = at(xs, load)
    j, fy = at(ys, slew)
    lo = v[i][j] + (v[i][j + 1] - v[i][j]) * fy
    hi = v[i + 1][j] + (v[i + 1][j + 1] - v[i + 1][j]) * fy
    return lo + (hi - lo) * fx

def main():
    netlist = json.load(open(sys.argv[1]))
    cap_ps = float(sys.argv[2]) if len(sys.argv) > 2 else 24 * 157
    count = int(sys.argv[3]) if len(sys.argv) > 3 else 30
    cells = liberty(LIBERTY)
    mod = max(netlist["modules"].values(), key=lambda m: len(m["cells"]))
    names = {}
    for n, net in mod["netnames"].items():
        for k, bit in enumerate(net["bits"]):
            if isinstance(bit, int) and (bit not in names or not net.get("hide_name")):
                names[bit] = n if len(net["bits"]) == 1 else "%s[%d]" % (n, k)
    load, driver, flops = defaultdict(float), {}, []
    for c in mod["cells"].values():
        if c["type"] not in cells:
            continue
        caps, out, arcs = cells[c["type"]]
        con = c["connections"]
        if c["type"].startswith("DFF"):
            flops.append((con["Q"][0], con["D"][0]))
            load[con["D"][0]] += caps.get("D", 0.02)
            continue
        ins = [(p, con[p][0]) for p in caps if p in con and isinstance(con[p][0], int)]
        for p, b in ins:
            load[b] += caps[p]
        driver[con[out][0]] = (c["type"], ins)
    arrival, slew, came = {}, {}, {}
    for q, _ in flops:
        arrival[q], slew[q], came[q] = 0.0, 0.06, None
    def settle(bit):
        stack = [bit]
        while stack:
            b = stack[-1]
            if b in arrival:
                stack.pop(); continue
            if b not in driver:
                arrival[b], slew[b], came[b] = 0.0, 0.06, None
                stack.pop(); continue
            typ, ins = driver[b]
            todo = [i for _, i in ins if i not in arrival]
            if todo:
                stack.extend(todo); continue
            best = (0.0, 0.06, None)
            for p, i in ins:
                for t in cells[typ][2].get(p, []):
                    d = max(lookup(t["cell_rise"], load[b], slew[i]), lookup(t["cell_fall"], load[b], slew[i]))
                    s = max(lookup(t["rise_transition"], load[b], slew[i]), lookup(t["fall_transition"], load[b], slew[i]))
                    if arrival[i] + d > best[0]:
                        best = (arrival[i] + d, s, i)
            arrival[b], slew[b], came[b] = best
            stack.pop()
    def start(b):
        while came.get(b) is not None:
            b = came[b]
        return re.sub(r"\[\d+\]", "", names.get(b, "?"))
    ends = defaultdict(lambda: [0.0, None, 0])
    for q, d in flops:
        settle(d)
        t = arrival[d] * 1000
        e = ends[re.sub(r"\[\d+\]", "", names.get(q, "?"))]
        e[2] += t > cap_ps
        if t > e[0]:
            e[0], e[1] = t, d
    worst = max((e[0] for e in ends.values()), default=0.0)
    over = sorted(((e[0], n, e[1], e[2]) for n, e in ends.items() if e[0] > cap_ps), reverse=True)
    print("slowest %.0f ps (%.1f FO4); %d of %d registers over %.0f ps" % (worst, worst / 157, len(over), len(ends), cap_ps))
    for t, n, d, bits in over[:count]:
        print("%8.0f %4d  %-50s from %s" % (t, bits, n[:50], start(d)[:60]))

if __name__ == "__main__":
    main()
