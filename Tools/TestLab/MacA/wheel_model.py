"""Offline Python 3.9+ numerical model of M240Wheel + scrollY rounding.
Run from the repository root. No device, app, network or user input.
Reference columns come from the release report, not from this host.
"""
import json
import math
import random
from pathlib import Path

FACTORS = dict(legacy=None, slow=.75, normal=1., fast=1.25)

class Wheel:
    def __init__(self, mode):
        self.factor = FACTORS[mode]
        self.last = self.period = None
        self.step = 32.
        self.remainder = 0.

    def tick(self, t, n, shortcut=False):
        if n == 0:
            return 0
        q, sign = abs(n), (1 if n > 0 else -1)
        prior = self.last
        self.last = (t, sign) if t is not None else None
        if shortcut or self.factor is None:
            self.last = self.period = None
            self.step = 32.
            value = 12. * n
        elif (t is None or prior is None or sign != prior[1] or t < prior[0]
              or math.nextafter(t, math.inf) >= prior[0] + .160):
            self.period = None
            self.step = 32.
            value = n * 32. * self.factor
        else:
            interval = (t - prior[0]) / q
            total = 32. * q
            for _ in range(min(4, q)):
                if math.nextafter(t, math.inf) >= prior[0] + .002:
                    smooth = interval if self.period is None else max(interval - .018, (interval + self.period) / 2.)
                    pace = min(1., max(0., (.160 - smooth) / .145))
                    self.step = min(self.step + 24., 32. + 88. * (pace * pace))
                    self.period = interval
                total += self.step - 32.
            value = sign * total * self.factor
        value += self.remainder
        whole = math.floor(abs(value))
        whole += abs(value) - whole >= .5
        assert whole <= 32767
        self.remainder = value - sign * whole
        return sign * whole

def ticks(mode, period_ms=15, n=10, epoch=1.1):
    w = Wheel(mode)
    return [w.tick(epoch + j * period_ms / 1000., 1) for j in range(n)]

def summaries():
    table = {}
    for mode in FACTORS:
        row = ticks(mode)
        w = Wheel(mode)
        direction = [w.tick(1. + i*.015, count) for i, count in enumerate([1]*5 + [-1, -1, 1])]
        assert direction[-3] == -row[0] and direction[-1] == row[0]
        table[mode] = dict(single=row[0], five_100ms=sum(ticks(mode, 100, 5)),
                           ten_15ms=sum(row), trace_15ms=row,
                           fast_per_count_div_single=sum(row)/(10*row[0]),
                           max_after_ramp=row[-1], reverse_trace=direction)
    return table

def merged(mode, count, dt_ms, first=1., offset=0.):
    one, group = Wheel(mode), Wheel(mode)
    for w in (one, group):
        w.tick(first, 1)
    steps = [one.tick(first + (i*dt_ms+offset)/1000., 1) for i in range(1,count+1)]
    together = group.tick(first + (count*dt_ms+offset)/1000., count)
    return dict(count=count, nominal_period_ms=dt_ms, packet_gap_ms=count*dt_ms+offset,
                split_trace=steps, split_px=sum(steps), grouped_px=together,
                grouped_change_pct=round(100.*(together/sum(steps)-1), 4))

def packet_test():
    n = 0
    for mode in ['slow','normal','fast']:
        for size in (2,3,4):
            for sign in (-1,1):
                for dt in (10,15,21,30,36):
                    one, group = Wheel(mode), Wheel(mode)
                    assert one.tick(1.,sign) == group.tick(1.,sign)
                    for j in range(6):
                        a = sum(one.tick(1. + dt*(j*size+i)/1000,sign) for i in range(1,size+1))
                        b = group.tick(1. + dt*(j+1)*size/1000, sign*size)
                        assert a == b
                        n += 1
    return n

def signed_test():
    rng = random.Random(11628)
    n = 0
    for mode in FACTORS:
        a, b = Wheel(mode), Wheel(mode)
        t = 1.
        for _ in range(16384):
            t += rng.choice([0,1,2,10,15,20,25,40,65,100,159,160,190])/1000
            count = rng.choice([1,1,1,2,3,4,5,10,127,128]) * rng.choice([-1,1])
            special = rng.random() < .05
            av, bv = a.tick(t,count,special), b.tick(t,-count,special)
            assert av == -bv and av*count > 0 and abs(av) <= 150*abs(count)
            n += 1
    return n

def main():
    published = json.loads(Path('Docs/M240-1.1.6-results.json').read_text())
    metrics = {m['name']:m['value'] for r in published['results'] for m in r.get('metrics', [])
               if m['name'].startswith('wheel_10_')}
    by_period = {str(p):sum(ticks('normal',p)) for p in (250,160,120,100,80,60,40,25,15,10)}
    assert {f'wheel_10_{p}ms':v for p,v in by_period.items()} == metrics
    edge = {}
    for period in [0.,1.999,2.,2.001,159.999,160.,160.001]:
        w = Wheel('normal')
        edge[str(period)] = sum(w.tick(1. + i*period/1000., 1) for i in range(10))
    extreme = {}
    for mode in FACTORS:
        w = Wheel(mode)
        for i in range(5):
            w.tick(1.+i*.010,1)
        extreme[mode] = w.tick(1.05,128)
    w = Wheel('normal')
    modifiers = [w.tick(1.+i*.015,1,short) for i,short in enumerate([False]*5+[True,True,False,False])]
    starts = {}
    for size in (1,2,3,4,5,10):
        w = Wheel('normal')
        starts[str(size)] = dict(first_packet=w.tick(1.,size), split=sum(ticks('normal',n=size)))
    return dict(scope='Python numerical model only. Outputs are wire pixel amounts, not HID measurements, detents, browser events or CSS distances.',
                commit='a0a9d5416fa661f59a12df145f507a8c0dfa7f00',
                isolated=summaries(), normal_10_by_ms=by_period, published_reference_matches=len(metrics),
                clock_10_normal_by_ms=edge, starts_15ms_normal=starts,
                combined_after_single_anchor_normal_excluding_anchor=[merged('normal',n,p) for n,p in
                    [(2,40),(2,80),(3,54),(4,39.99975),(4,40),(4,40.00025),(4,15),(5,15),(10,15)]],
                merged_matches_below_160ms=packet_test(), signed_pairs=signed_test(),
                positive_128_after_fast=extreme, ctrl_option_or_cmd_at_positions_6_7=modifiers)

if __name__=='__main__':
    print(json.dumps(main(), indent=2, allow_nan=False))
