#!/usr/bin/env python3
"""Bounded, read-only Mac A observation. Run during an agreed test window.

Usage: python3 m240_observe.py 120 > observation.jsonl
An episode is a TwinDesk session filter observed on then off. It is not proof
of IOHID ownership, the peer receiving input or a successful round trip.
No event tap is installed. No HID reports, key events, network payloads,
window titles, app names, absolute positions or IDs are logged. macOS only.
"""
import argparse
import ctypes as c
import json
import math
import os
import subprocess
import time

P, I, U, F = c.c_void_p, c.c_int32, c.c_uint32, c.c_double
cg = c.CDLL('/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics')
cf = c.CDLL('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
proc = c.CDLL('/usr/lib/libproc.dylib')
io = c.CDLL('/System/Library/Frameworks/IOKit.framework/IOKit')
APP = b'/Applications/TwinDesk Lab.app/Contents/MacOS/TwinDeskLab'
now = time.monotonic

class Point(c.Structure):
    _fields_ = [('x', F), ('y', F)]

class Rect(c.Structure):
    _fields_ = [('origin', Point), ('size', Point)]

class Tap(c.Structure):
    # CGEventTypes.h, CGEventTapInformation
    _fields_ = [('index', U), ('where', U), ('options', U), ('mask', c.c_uint64),
                ('owner', I), ('target', I), ('enabled', c.c_bool),
                ('latencies', c.c_float * 3)]

def api(lib, name, result, *args):
    f = getattr(lib, name)
    f.argtypes, f.restype = args, result
    return f

list_taps = api(cg, 'CGGetEventTapList', I, U, P, P)
event = api(cg, 'CGEventCreate', P, P)
position = api(cg, 'CGEventGetLocation', Point, P)
windows = api(cg, 'CGWindowListCopyWindowInfo', P, U, U)
rect = api(cg, 'CGRectMakeWithDictionaryRepresentation', c.c_bool, P, P)
length = api(cf, 'CFArrayGetCount', c.c_long, P)
item = api(cf, 'CFArrayGetValueAtIndex', P, P, c.c_long)
get = api(cf, 'CFDictionaryGetValue', P, P, P)
number = api(cf, 'CFNumberGetValue', c.c_bool, P, c.c_long, P)
release = api(cf, 'CFRelease', None, P)
path = api(proc, 'proc_pidpath', I, I, P, U)
children = api(proc, 'proc_listchildpids', I, I, P, I)
keys = {k: P.in_dll(cg, 'kCGWindow' + k) for k in ('OwnerPID','Layer','Number','Bounds')}
entries = (Tap * 512)()
matching = api(io, 'IOServiceMatching', P, c.c_char_p)
services = api(io, 'IOServiceGetMatchingServices', I, U, P, P)
iterate = api(io, 'IOIteratorNext', U, U)
drop = api(io, 'IOObjectRelease', I, U)
prop = api(io, 'IORegistryEntryCreateCFProperty', P, U, P, P, U)
make = api(cf, 'CFStringCreateWithCString', P, P, c.c_char_p, U)
eq = api(cf, 'CFEqual', c.c_bool, P, P)
conforms = api(io, 'IOObjectConformsTo', U, U, c.c_char_p)
subnodes = api(io, 'IORegistryEntryGetChildIterator', I, U, c.c_char_p, P)
product = make(None, b'Product', 0x08000100)
model = make(None, b'LOGI M240 B', 0x08000100)

def hid_clients():
    # Metadata only. The worker normally has two IOHIDDevice objects
    # while waiting, one during handoff. This is not a seize flag.
    it = U()
    if services(0, matching(b'IOHIDDevice'), c.byref(it)):
        return None
    seen = []
    try:
        while True:
            dev = iterate(it)
            if not dev:
                break
            value = prop(dev, product, None, 0)
            try:
                if not value or not eq(value, model):
                    continue
                kids = U()
                if subnodes(dev, b'IOService', c.byref(kids)):
                    return None
                n = 0
                try:
                    while True:
                        node = iterate(kids)
                        if not node:
                            break
                        n += bool(conforms(node, b'IOHIDLibUserClient'))
                        drop(node)
                finally:
                    drop(kids)
                seen.append(n)
            finally:
                if value:
                    release(value)
                drop(dev)
        return seen[0] if len(seen)==1 else None
    finally:
        drop(it)
# Session filter used by DesktopHandoff. Never inspect any event data.
required = sum(1 << n for n in (1,2,3,4,5,6,7,10,11,12,22,25,26,27))

def integer(info, key):
    raw, n = get(info, keys[key]), I()
    return n.value if raw and number(raw, 3, c.byref(n)) else None

def panel_and_window(pid):
    # Only the first layer-0 window and presence of TwinDesk's ordinary
    # 128x128 panel. This is a stacking proxy, not keyboard focus or color.
    data = windows(1, 0)
    if not data:
        return None, None
    front, panel = None, False
    try:
        for idx in range(length(data)):
            info = item(data, idx)
            owner = integer(info, 'OwnerPID')
            if front is None and integer(info, 'Layer') == 0:
                front = (owner, integer(info, 'Number'))
            if owner == pid:
                value, box = get(info, keys['Bounds']), Rect()
                if value and rect(value, c.byref(box)) and (box.size.x, box.size.y) == (128,128):
                    panel = True
        return front, panel
    finally:
        release(data)

def ours(pid):
    buf = c.create_string_buffer(4096)
    return pid > 1 and path(pid, buf, len(buf)) > 0 and buf.value == APP

def workers(pid):
    result = (I * 64)()
    if children(pid, result, c.sizeof(result)) < 0:
        return None
    return tuple(sorted(x for x in result if x and ours(x)))

def parent():
    pids = subprocess.run(['/usr/bin/pgrep', '-x', 'TwinDeskLab'], text=True,
                          capture_output=True).stdout.split()
    roots = [int(p) for p in pids if ours(int(p))]
    subs = {kid for pid in roots for kid in workers(pid) or ()}
    left = set(roots) - subs
    if len(left) != 1:
        raise SystemExit('Expected one running installed TwinDesk Lab')
    return left.pop()

def active(pid):
    n = U()
    if list_taps(len(entries), entries, c.byref(n)) or n.value >= len(entries):
        return None
    return any(t.enabled and t.owner == pid and t.where == 1 and t.options == 0
               and t.mask & required == required for t in entries[:n.value])

def cursor():
    sample = event(None)
    if not sample:
        return None
    try:
        point = position(sample)
        return (point.x, point.y)
    finally:
        release(sample)

def performance(pid, kids):
    ids = [pid, *(kids or ())]
    raw = subprocess.run(['/bin/ps', '-p', ','.join(map(str, ids)), '-o', 'pid=,pcpu=,rss='],
                         capture_output=True, text=True, env={'LC_ALL':'C'}).stdout
    rows = [row.split() for row in raw.splitlines() if len(row.split()) == 3]
    if len(rows) != len(ids):
        return {}
    return {'ps_cpu_pct': round(sum(float(r[1]) for r in rows), 1),
            'rss_mib': round(sum(int(r[2]) for r in rows)/1024, 2)}

def run(seconds):
    pid = parent()
    start = now()
    def emit(kind, **data):
        print(json.dumps(dict(t=round(now()-start,3),kind=kind,**data)), flush=True)
    epoch = None
    last = None
    next_check = next_stats = next_window = 0
    gap = 0
    previous = start
    prior_front = None
    unique = set()
    total = missing = complete = 0
    emit('start', seconds=seconds)
    try:
        while now()-start < seconds:
            t = now()
            gap = max(gap, t-previous)
            previous = t
            if t >= next_check:
                if not ours(pid):
                    emit('app_exit')
                    break
                if epoch is None:
                    prior_front, _ = panel_and_window(pid)
                next_check = t + .5
            state = active(pid)
            total += 1
            if state is None:
                missing += 1
                if epoch: epoch['gaps'] += 1
            elif state:
                p = cursor()
                if epoch is None:
                    began = t
                    origin = p
                    owner = workers(pid)
                    current, panel = panel_and_window(pid)
                    front = prior_front or current
                    epoch = dict(anchored=last is False, samples=0, gaps=0, drift_pt=0.0,
                                 initial_workers=len(owner) if owner is not None else None,
                                 same_workers=True, window_sampled=0, front_app_changed=False, one_client=0,
                                 front_window_changed=False, ordinary_panel=bool(panel))
                    next_window = t
                    emit('on', workers=epoch['initial_workers'])
                if origin is not None and p is not None:
                    epoch['samples'] += 1
                    epoch['drift_pt'] = max(epoch['drift_pt'], math.dist(p, origin))
                else:
                    epoch['gaps'] += 1
                if t >= next_window:
                    current, panel = panel_and_window(pid)
                    epoch['one_client'] += int(hid_clients()==1)
                    epoch['ordinary_panel'] |= bool(panel)
                    if front and current:
                        epoch['window_sampled'] += 1
                        epoch['front_app_changed'] |= front[0] != current[0]
                        epoch['front_window_changed'] |= front != current
                    epoch['same_workers'] &= workers(pid) == owner
                    next_window = t + .10
            elif epoch is not None:
                epoch['filter_ms'] = round(1000*(t-began), 1)
                epoch['drift_pt'] = round(epoch['drift_pt'], 3)
                epoch['same_workers'] &= workers(pid) == owner
                complete += int(epoch['anchored'])
                emit('off', **epoch)
                epoch = None
            if state is not None:
                last = state
            if t >= next_stats:
                kids = workers(pid)
                unique.update(kids or ())
                emit('performance', workers=len(kids) if kids is not None else None,
                     filter_on=state, hid_clients=hid_clients(), **performance(pid, kids))
                next_stats = t + 2.0
            time.sleep(max(0, .0125-(now()-t)))
    except KeyboardInterrupt:
        pass
    emit('end', complete_filter_intervals=complete, distinct_workers=len(unique),
         polls=total, unavailable=missing, unfinished=epoch is not None, worst_poll_ms=round(gap*1000,1))

if __name__ == '__main__':
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument('seconds', type=int, nargs='?', default=120)
    parsed = args.parse_args()
    if not 1 <= parsed.seconds <= 900:
        args.error('Choose 1 to 900 seconds')
    run(parsed.seconds)
