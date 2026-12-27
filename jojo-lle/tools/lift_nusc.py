#!/usr/bin/env python3
"""lift_nusc.py EBOOT.elf --spu <spu folder>

Two corrections to the SPU images tools/build_spu_workloads.py lifts from this game, both for its
sound engine (nusc). Run it after build_spu_workloads.py; it edits <spu>/spu_workloads.c.

  - The IS14 decoder plugin is linked at LS 0 but the sound task streams it to LS 0x24500 and points
    three calls (and their two branch hints) at its own functions. Lifted at LS 0 it could only run on
    the interpreter, so it is lifted again at 0x24500 with those calls in place, as image 426.
  - The sound task itself is registered over its code only (LS 0x3010-0xF080): it zeroes its first
    16 bytes and rewrites its data, so the whole segment never matches the EBOOT once it has run.
"""
import argparse, os, re, struct, subprocess, sys

here = os.path.dirname(os.path.abspath(__file__))
toolkit = os.environ.get('PS3RECOMP', os.path.join(here, '..', '..', 'ps3recomp'))
sys.path.insert(0, os.path.join(toolkit, 'tools'))
import lift_jobmods as lj          # noqa: E402
from wrap_spu_elf import wrap      # noqa: E402

EA, BASE, SPAN, IMAGE = 0x01FAEA00, 0x24500, 0x7730, 426
VA_OFFSET = 0x10000                # guest address = file offset + this (the first PT_LOAD)
LINKED = 'spu_0005_at_01F9EA00'    # the same plugin as lifted at LS 0: its functions
NAME = 'is14_at_24500'
CALLS = [(0xB0C, 0x9E30), (0xE6C, 0x9E30), (0xF28, 0x3580)]       # brsl r0, <task function>
HINTS = [(0xAC4, 0xB0C, 0x9E30), (0xE2C, 0xE6C, 0x9E30)]          # hbrr <the call>, <task function>


def rel(at, to):
    return ((to - (BASE + at)) >> 2) & 0xFFFF


def replace(text, old, new):
    if text.count(old) != 1:
        sys.exit(f'spu_workloads.c is not as expected ({text.count(old)} x {old.strip()!r})')
    return text.replace(old, new)


ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
ap.add_argument('eboot')
ap.add_argument('--spu', required=True)
a = ap.parse_args()

with open(a.eboot, 'rb') as f:
    f.seek(EA - VA_OFFSET)
    raw = bytearray(f.read(SPAN))
for at, to in CALLS:
    struct.pack_into('>I', raw, at, 0x33000000 | rel(at, to) << 7)
for at, br, to in HINTS:
    ro = (br - at) >> 2
    struct.pack_into('>I', raw, at, 0x12000000 | (ro >> 7 & 3) << 23 | rel(at, to) << 7 | ro & 0x7F)
raw = bytes(raw)

old = open(os.path.join(a.spu, LINKED, 'spu_recomp.c')).read()
funcs = {int(x, 16) for x in re.findall(r'_spu_func_([0-9A-F]{8})\(spu_context\* ctx\) \{', old)}
entries = funcs | set(lj.manual_link_targets(raw, base=0)) | set(lj.switch_table_targets(raw, base=0)) | {0}
out = os.path.join(a.spu, NAME)
os.makedirs(out, exist_ok=True)
tmp = os.path.join(a.spu, '_tmp_is14.elf')
with open(tmp, 'wb') as f:
    f.write(wrap(raw, base=BASE, entry=BASE))
r = subprocess.run([sys.executable, os.path.join(toolkit, 'tools', 'spu_lifter.py'), '--auto-functions', tmp,
                    '--base', hex(BASE), '--symbol-prefix', NAME + '_', '-o', out, '--source-name', 'spu_recomp.c',
                    '--header-name', 'spu_recomp.h', '--code-end', hex(BASE + SPAN), '--extra-funcs',
                    ','.join(hex(BASE + x) for x in sorted(entries) if x < SPAN)], capture_output=True, text=True)
os.remove(tmp)
if r.returncode:
    sys.exit(f'{NAME}: lift failed\n{r.stderr[-3000:]}')
for fn in ('spu_recomp.c', 'spu_recomp.h'):
    p = os.path.join(out, fn)
    t = open(p).read()
    open(p, 'w').write(re.sub(r'#include "(?:\.\./)+runtime/spu/', '#include "', t))

p = os.path.join(a.spu, 'spu_workloads.c')
s = open(p).read()
s = replace(s, 'void jojo_spu_register_all(void)\n',
            f'extern void {NAME}_spu_recomp_register(void);\nvoid jojo_spu_register_all(void)\n')
s = replace(s, f'    spu_overlay_register_region_at(0x{EA:08X}u, 0x0u, 0x{SPAN:X}u, 6);\n',
            f'    spu_begin_image({IMAGE}); {NAME}_spu_recomp_register();   /* tools/lift_nusc.py */\n'
            f'    spu_overlay_register_region_at(0x{EA:08X}u, 0x{BASE:X}u, 0x{SPAN:X}u, {IMAGE});\n')
s = replace(s, '    spu_overlay_register_region_at(0x01F9FE00u, 0x3000u, 0xC0C0u, 2);\n',
            '    spu_overlay_register_region_at(0x01F9FE10u, 0x3010u, 0xC070u, 2);   /* its code only: tools/lift_nusc.py */\n')
open(p, 'w').write(s)
print(f'{NAME}: {len(entries)} entries -> image {IMAGE}; {p} updated')
