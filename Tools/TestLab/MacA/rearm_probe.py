"""Bounded metadata-only probe for short M240 handoff transitions.

Run python3 -B rearm_probe.py 90. No device is opened and no test is
triggered. Collect only counts. A client is not an owner or a process.
Samples spanning a filter change are marked unknown. A count can still
change during an IORegistry walk.
"""
import argparse
import json
import time

from m240_observe import active, hid_clients, now, ours, parent, workers


def run(seconds):
    pid = parent()
    start = now()
    previous = None
    poll = 0
    worst = 0
    last = start
    while now()-start < seconds:
        t = now()
        worst = max(worst, t-last)
        last = t
        if not ours(pid):
            print(json.dumps({'t': round(t-start, 4), 'app_exit': True}), flush=True)
            return
        before = active(pid)
        count = hid_clients()
        kids = workers(pid)
        after = active(pid)
        state = (before if before == after else None, count,
                 len(kids) if kids is not None else None)
        poll += 1
        if previous != state:
            print(json.dumps(dict(t=round(t-start, 4), poll=poll,
                                  filter_on=state[0], clients=state[1],
                                  workers=state[2])), flush=True)
            previous = state
        time.sleep(max(0, .008-(now()-t)))
    print(json.dumps(dict(t=round(now()-start, 4), polls=poll,
                          worst_poll_ms=round(worst*1000, 2))), flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('seconds', type=int, nargs='?', default=90)
    args = parser.parse_args()
    if not 1 <= args.seconds <= 180:
        parser.error('Choose 1 to 180 seconds')
    run(args.seconds)
