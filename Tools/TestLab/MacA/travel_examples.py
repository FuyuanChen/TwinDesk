"""Offline numeric checks for the 1.1.1 formulas, using synthetic inputs only.

python3 -B Tools/TestLab/MacA/travel_examples.py
No app or device access. This is not a Swift test or a measured failure rate.
Coordinates are logical points. Times are synthetic milliseconds.
"""
import json
import math


def horizontal(start, anchor, reports):
    """Restricted DesktopM240Travel case. Screen samples at 100,108,116 ms.

    One non-clipped segment, no intermediate fit points. Valid same-epoch
    samples all move outward. The final screen observation is at distance 0.
    """
    assert start > anchor > .5
    assert all(100 < t <= 116 and dx > 0 for t, dx in reports)
    raw = sum(dx for t, dx in reports if t <= 108)
    delta = start - anchor
    gain = 1.0
    if raw >= 4 and delta >= 5:
        slope = (delta * raw) / (raw * raw)
        if .5 <= slope <= 2.5 and abs(delta - slope * raw) <= max(1.5, .12 * delta):
            gain = slope
    remaining = anchor
    extra = None
    for t, counts in reports:
        if t <= 108:
            continue
        dx = counts * gain
        if extra is not None:
            extra += dx
        elif dx >= remaining:
            extra = dx - remaining
        else:
            remaining -= dx
    if extra is None:
        return dict(measured=False, gain=1, inset=0)
    return dict(measured=True, gain=gain, inset=extra)


def examples():
    # Ideal 2 + 8, outward on A, then the same split on B.
    ideal = horizontal(12, 2, [(104, 10), (112, 10)])
    assert ideal == dict(measured=True, gain=1, inset=8)
    b_edge = 1439
    b_left_x = b_edge - ideal['inset']
    b_right_x = ideal['inset']
    assert (b_left_x, b_right_x) == (1431, 8)
    toward_a = 10
    x_on_b = b_left_x + 6
    back_extra = toward_a - (b_edge - x_on_b)
    assert back_extra == 8

    # No intermediate screen observation. Only one timestamp moves.
    phase = [horizontal(12, 2, [(100.01, 10), (t, 10), (115.99, 10)])
             for t in (107.99, 108.01)]
    assert [r['inset'] for r in phase] == [3, 18]
    assert [r['gain'] for r in phase] == [.5, 1]

    # The fitted 15/11 scale leaves a tiny positive distance at an exact hit.
    exact = horizontal(30, 15, [(104, 11), (112, 11)])
    assert 0 < 15 - 11 * (15 / 11) < 1e-9 and not exact['measured']
    grid = [(d, raw) for d in range(5, 65) for raw in range(4, 65)
            if .5 <= d / raw <= 2.5]
    missed = sum(not horizontal(2*d, d, [(104, raw), (112, raw)])['measured']
                 for d, raw in grid)

    # Return to A. DesktopCapture tests exactness BEFORE adding queued motion.
    before_tail, tail = 3 - 2, -1
    request_push = before_tail == 0
    final_inset = max(0, before_tail + tail)
    assert final_inset == 0 and not request_push

    # On an exact return, vertical-only travel already applied by macOS on A
    # precedes the outward push. Heights are usable spans, not pixel counts.
    a_span, b_span = 1080, 900
    current_y, pre_push_dy = 600, 60
    replay_y = (current_y - pre_push_dy) / a_span * b_span + pre_push_dy
    expected_y = current_y / a_span * b_span
    assert math.isclose(replay_y - expected_y, 10)
    return dict(ideal=ideal, return_inset=back_extra, phase=phase,
                exact_touch=exact, synthetic_exact_grid=len(grid),
                synthetic_missed_splits=missed, push_armed=request_push,
                final_inset=final_inset, reentry_y=replay_y, expected_y=expected_y)


if __name__ == '__main__':
    print(json.dumps(examples(), indent=2))
