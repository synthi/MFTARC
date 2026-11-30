"""p06 - |delta| histogram per input mode, with an LED cue on ring 1.

Ring 1 is the cue: HALF bar = turn SLOWLY, FULL ring = turn FAST,
ring off = stop and wait. Turn KNOB 1 only.

    python3 p06_delta_stats.py [seconds] [gate]
"""

import sys
import time

import mido

from common import (IND_BAR, banner, cc, enter_native, find_ports,
                    indicator_block, input_block, leave_native, send_blocks,
                    wait_for_first_cc)

PHASES = [
    ("raw", 0, 0),
    ("velocity ss=3", 1, 3),
    ("velocity ss=17", 1, 17),
]
CUE_SLOW = 30
CUE_FAST = 127


def cue(out, pos):
    cc(out, 64, pos)


def collect(inp, seconds):
    hist = {}
    count = 0
    started = time.monotonic()
    while time.monotonic() - started < seconds:
        for msg in inp.iter_pending():
            if msg.type == "control_change" and msg.control == 64:
                d = abs(msg.value - 64)
                hist[d] = hist.get(d, 0) + 1
                count += 1
        time.sleep(0.001)
    return hist, count


def main(seconds=5.0, gate=150.0):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)
    banner("p06 - |delta| histogram with LED cue")
    enter_native(out)
    send_blocks(out, [indicator_block(0, IND_BAR, 0, 0)])
    print("CUE on ring 1: HALF = turn SLOW, FULL = turn FAST, OFF = stop.")
    print("Press KNOB 1 once to start.")
    sys.stdout.flush()
    results = []
    with mido.open_input(in_name) as inp:
        wait_for_first_cc(inp, gate)
        for label, mode, step in PHASES:
            send_blocks(out, [input_block(0, mode, step)])
            time.sleep(0.2)
            for speed, pos in (("SLOW", CUE_SLOW), ("FAST", CUE_FAST)):
                cue(out, pos)
                print(">>> %s %s: cue %d, %.0f s" % (label, speed, pos, seconds))
                sys.stdout.flush()
                time.sleep(0.4)
                hist, count = collect(inp, seconds)
                cue(out, 0)
                hist_s = " ".join("%d:%d" % (k, hist[k]) for k in sorted(hist))
                print("    events %d  |delta| -> %s" % (count, hist_s or "none"))
                sys.stdout.flush()
                results.append((label, speed, count, hist_s))
                time.sleep(0.6)
        leave_native(out)
    print()
    banner("summary")
    for label, speed, count, hist_s in results:
        print("%-14s %-5s n=%-5d %s" % (label, speed, count, hist_s))
    return 0


if __name__ == "__main__":
    sys.exit(main(*[float(a) for a in sys.argv[1:3]]))
