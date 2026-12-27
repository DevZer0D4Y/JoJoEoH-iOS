#!/usr/bin/env python3
"""split_containers.py <functions.json> <ppu_recomp.h of a first lift> <out.json> [--min 4]

A first lift's mid-function pass defines func_X for every address something branches
or calls into the middle of a function, each as a copy of the code from X to its
container's end (up to 24 KB). Where the loader's OPD list missed many functions (code
without descriptors: statically linked middleware, TOC thunks) one container gets
thousands of such entries and the lift grows ~10x (JoJo EoH: 5.4 GB -> 495 MB).
This cuts every container with >= --min interior entries at those entries instead:
each piece falls through to the next (the lifter chains fall-through), no duplication.
"""
import bisect, json, re, sys
from collections import defaultdict

args = [a for a in sys.argv[1:] if not a.startswith("--")]
mn = int(sys.argv[sys.argv.index("--min") + 1]) if "--min" in sys.argv else 4
fl = json.load(open(args[0]))
fs = sorted((int(x["start"], 16), int(x["end"], 16)) for x in fl)
starts = [s for s, _ in fs]
orig = set(starts)
defined = [int(m.group(1), 16) for m in re.finditer(r"^void func_([0-9A-F]{8})\(ppu_context\* ctx\);", open(args[1]).read(), re.M)]
inner = defaultdict(list)
for a in defined:
    if a in orig:
        continue
    k = bisect.bisect_right(starts, a) - 1
    if k >= 0 and a < fs[k][1]:
        inner[fs[k]].append(a)
out, n = [], 0
for x in fl:
    s, e = int(x["start"], 16), int(x["end"], 16)
    cuts = sorted(inner.get((s, e), []))
    if len(cuts) < mn:
        out.append(x)
        continue
    pts = [s] + cuts + [e]
    for i in range(len(pts) - 1):
        y = dict(x) if i == 0 else {"toc": x.get("toc")}
        y["start"], y["end"] = hex(pts[i]), hex(pts[i + 1])
        out.append(y)
    n += len(cuts)
json.dump(out, open(args[2], "w"))
print(f"{len(fl)} -> {len(out)} functions ({n} split points)")
