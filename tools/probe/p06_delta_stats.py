"""p06 - histogram of |delta| while turning slowly and fast, per input mode.

Raw mode (mm=0) and velocity mode (mm=1) with max step 3 and 17.
Turn KNOB 1 only: the script reconfigures knob 1 for each phase.

    python3 p06_delta_stats.py [seconds-per-phase]
"""

import sys
import time

import mido

from common import (banner, enter_native, find_ports, leave_native,
                    send_blocks, input_block)

PHASES = [
    ("raw", 0, 0),
    ("velocity ss=3", 1, 3),
    ("velocity ss=17", 1, 17),
]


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


def main(seconds=6.0):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)

    banner("p06 - |delta| histogram")
    enter_native(out)

    results = []
    with mido.open_input(in_name) as inp:
        for label, mode, step in PHASES:
            send_blocks(out, [input_block(0, mode, step)])
            time.sleep(0.2)
            for speed in ("SLOW", "FAST"):
                print("\n>>> %s: turn knob 1 %s for %.0f s" % (label, speed, seconds))
                sys.stdout.flush()
                hist, count = collect(inp, seconds)
                hist_s = " ".join("%d:%d" % (k, hist[k]) for k in sorted(hist))
                print("    events %d  |delta| -> %s" % (count, hist_s or "none"))
                results.append((label, speed, count, hist_s))

    leave_native(out)
    print()
    banner("summary")
    for label, speed, count, hist_s in results:
        print("%-14s %-5s n=%-5d %s" % (label, speed, count, hist_s))
    print()
    print("OBSERVE: in velocity mode, does fast turning give larger steps?")
    return 0


if __name__ == "__main__":
    sys.exit(main(*[float(a) for a in sys.argv[1:2]]))
