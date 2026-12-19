"""Report of a native sampler file (v2-worker-cost, testing): the belt v2 worker's samples from
`--belt-v2-sampler=<file>` (client/native/belt_sim/src/native_sampler.h) resolved with belt_sim's .map file.

    python tools/belt_live/v2/sampler_report.py <samples> [--map <dll.map>] [--top 40] [--under <name>]

Prints the busy share by function: self (the first frame inside the library, a CRT leaf counted to its caller) and
total (every function on the sampled stack once). Samples whose first library frame is the worker's own loop are the
worker waiting for a job and are left out of the busy count. --under <name> keeps only samples with <name> on the stack.
"""
import argparse
import bisect
import collections
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[3]


def demangle(sym):
    if not sym.startswith("?"):
        return sym
    m = re.match(r"\?([^@]+)@([^@]*)@", sym)
    if not m:
        return sym
    name, cls = m.group(1), m.group(2)
    if name.startswith("?0"):
        name = cls
    elif name.startswith("?1"):
        name = "~" + cls
    elif name.startswith("?"):
        name = "operator" + name
    if cls and not cls.startswith("?") and not cls.startswith("$"):
        return "%s::%s" % (cls, name)
    return name


def load_map(path):
    pref = None
    addrs, names = [], []
    for line in open(path, encoding="utf-8", errors="replace"):
        if pref is None:
            m = re.search(r"Preferred load address is ([0-9a-fA-F]+)", line)
            if m:
                pref = int(m.group(1), 16)
            continue
        parts = line.split()
        if len(parts) >= 4 and re.fullmatch(r"[0-9a-fA-F]{4}:[0-9a-fA-F]{8}", parts[0]) and re.fullmatch(r"[0-9a-fA-F]{16}", parts[2]):
            a = int(parts[2], 16) - pref
            if a > 0:
                addrs.append(a)
                names.append(demangle(parts[1]))
    order = sorted(range(len(addrs)), key=addrs.__getitem__)
    return [addrs[i] for i in order], [names[i] for i in order]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("samples")
    ap.add_argument("--map", default=str(ROOT / "client/native/bin/belt_sim.windows.template_release.x86_64.map"))
    ap.add_argument("--top", type=int, default=40)
    ap.add_argument("--under", default="")
    a = ap.parse_args()
    addrs, names = load_map(a.map)

    cache = {}

    def name_of(off):
        if off == 0:
            return None
        if off not in cache:
            i = bisect.bisect_right(addrs, off) - 1
            cache[off] = names[i] if i >= 0 else "?"
        return cache[off]

    self_c, tot_c = collections.Counter(), collections.Counter()
    total = busy = 0
    for line in open(a.samples, encoding="utf-8", errors="replace"):
        if line.startswith("#"):
            continue
        parts = line.split()
        if not parts:
            continue
        frames = [name_of(int(x, 16)) for x in parts[1:]]
        lib = [f for f in frames if f]
        total += 1
        if not lib or lib[0].endswith("worker_loop") and frames[0] is None and len(lib) <= 2:
            continue
        if a.under and not any(a.under in f for f in lib):
            continue
        busy += 1
        self_c[lib[0] + ("" if frames[0] else " [+CRT/OS]")] += 1
        for f in set(lib):
            tot_c[f] += 1
    print("samples %d, busy %d (%.1f%%)%s" % (total, busy, 100.0 * busy / max(1, total), " under " + a.under if a.under else ""))
    print("\n-- self (first library frame) --")
    for f, n in self_c.most_common(a.top):
        print("%6.2f%%  %s" % (100.0 * n / max(1, busy), f))
    print("\n-- total (on the stack) --")
    for f, n in tot_c.most_common(a.top):
        print("%6.2f%%  %s" % (100.0 * n / max(1, busy), f))


if __name__ == "__main__":
    main()
