"""Observe a LEFT peer only. Run alongside m240_observe.py on Mac A.

python3 -B edge_sample.py 120 > edges.jsonl

An observed edge followed by the app filter is a local timing proxy.
The two states may first appear in one poll. No positions or IDs are logged.
Do not activate the manual control button during a physical trial.
"""
import argparse
import ctypes as c
import json
import time

from m240_observe import I, P, U, Rect, active, api, cg, cursor, now, ours, parent

get_screen_ids = api(cg, 'CGGetActiveDisplayList', I, U, P, P)
bounds = api(cg, 'CGDisplayBounds', Rect, U)


def displays():
    ids, n = (U * 32)(), U()
    if get_screen_ids(len(ids), ids, c.byref(n)) or not n.value:
        raise SystemExit('Display list unavailable')
    return [bounds(screen_id) for screen_id in ids[:n.value]]


def left_distance(point, screens):
    if point is None:
        return None
    x, y = point
    left = [d.origin.x for d in screens if d.origin.y <= y < d.origin.y + d.size.y]
    return x - min(left) if left else None


def run(seconds):
    pid = parent()
    start = now()

    def emit(kind, **data):
        print(json.dumps(dict(t=round(now()-start, 3), kind=kind, **data)), flush=True)

    armed, armed_at, last = False, None, None
    screens = displays()
    emit('start', screens=len(screens))
    next_refresh = start + 2
    while now() - start < seconds:
        t = now()
        if t >= next_refresh:
            if not ours(pid):
                emit('app_exit')
                break
            screens = displays()
            next_refresh = t + 2
        d = left_distance(cursor(), screens)
        state = active(pid)
        if state is None or d is None:
            time.sleep(.01)
            continue
        if not state and last:
            emit('filter_off', inset_pt=round(d, 2))
            armed_at = None
        if not state and d >= 6:
            if armed_at is not None:
                emit('no_observed_filter', edge_ms=round(1000*(t-armed_at), 1))
            armed = True
            armed_at = None
        if armed and 0 <= d <= .5:
            armed_at = t
            armed = False
        if state and last is False:
            delay = round(1000*(t-armed_at), 1) if armed_at is not None else None
            emit('filter_on', edge_to_filter_ms=delay)
            armed_at = None
            armed = False
        last = state
        time.sleep(max(0, .0083 - (now()-t)))
    emit('end', pending_edge=armed_at is not None, filter_on=last)


if __name__ == '__main__':
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument('seconds', type=int, nargs='?', default=120)
    parsed = args.parse_args()
    if not 1 <= parsed.seconds <= 900:
        args.error('Choose 1 to 900 seconds')
    run(parsed.seconds)
