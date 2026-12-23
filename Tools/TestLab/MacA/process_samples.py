"""Per-role CPU and RSS for the installed Mac A app and direct helpers.

Run python3 -B process_samples.py 1200. This observer only reads process
metadata. Neither process IDs nor command line arguments are emitted.
CPU uses the ps moving average. Shared RSS may count pages twice.
"""
import argparse
import json
import subprocess
import time

from m240_observe import now, ours, parent, workers


def sample(pid, children):
    roles = [pid, *children]
    result = subprocess.run(
        ['/bin/ps', '-p', ','.join(map(str, roles)), '-o', 'pid=,pcpu=,rss='],
        capture_output=True, text=True, env={'LC_ALL': 'C'})
    stats = {}
    for line in result.stdout.splitlines():
        if len(line.split()) != 3:
            continue
        key, cpu, rss = line.split()
        stats[int(key)] = (float(cpu), int(rss))
    if result.returncode or set(stats) != set(roles) or workers(pid) != children:
        return None
    row = {'children': len(children)}
    for role, group in [('app', [pid]), ('workers', children)]:
        if group:
            row[role] = {'cpu_pct': round(sum(stats[k][0] for k in group), 1),
                         'rss_mib': round(sum(stats[k][1] for k in group) / 1024, 2)}
    return row


def run(seconds):
    pid = parent()
    start = now()
    previous = None
    while now() - start < seconds:
        t = now()
        if not ours(pid):
            print(json.dumps({'t': round(t-start, 3), 'app_exit': True}), flush=True)
            return
        kids = workers(pid)
        stats = sample(pid, kids) if kids is not None else None
        row = stats or {'unavailable': True}
        if stats is not None:
            row['children_changed'] = previous is not None and kids != previous
            previous = kids
        print(json.dumps(dict(t=round(t-start, 3), **row)), flush=True)
        time.sleep(max(0, min(2, start+seconds-t) - (now()-t)))
    print(json.dumps({'t': round(now()-start, 3), 'finished': True}), flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('seconds', type=int, nargs='?', default=1200)
    args = parser.parse_args()
    if not 1 <= args.seconds <= 1800:
        parser.error('Choose 1 to 1800 seconds')
    run(args.seconds)
