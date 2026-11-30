"""p05 - throughput: drive 4 rings at 30/60/120/250 messages per second.

Reports the real send rate and timing jitter; the operator reports flicker.

    python3 p05_throughput.py [gate]
"""

import math
import sys
import time

import mido

from common import (IND_BLEND, banner, cc, enter_native, find_ports,
                    indicator_block, leave_native, send_blocks,
                    wait_for_first_cc)

RATES = (30, 60, 120, 250)
DURATION = 5.0


def run_rate(out, rate):
    banner("%d msg/s over 4 rings, %.0f s" % (rate, DURATION))
    send_blocks(out, [indicator_block(i, IND_BLEND, 0, 0) for i in range(4)])
    time.sleep(0.2)
    slot = 1.0 / rate
    started = time.monotonic()
    next_at = started
    sent = 0
    worst_late = 0.0
    late_slots = 0
    t = 0.0
    while True:
        now = time.monotonic()
        elapsed = now - started
        if elapsed >= DURATION:
            break
        ring = sent % 4
        pos = int(64 + 63 * math.sin(2 * math.pi * (t + ring * 0.25)))
        cc(out, 64 + ring, max(0, min(127, pos)))
        sent += 1
        t += slot
        next_at += slot
        delay = next_at - time.monotonic()
        if delay > 0:
            time.sleep(delay)
        else:
            late_slots += 1
            worst_late = max(worst_late, -delay)
            next_at = time.monotonic()
    elapsed = time.monotonic() - started
    print("  sent %d msgs, achieved %.1f/s" % (sent, sent / elapsed))
    print("  late slots %d/%d, worst %.1f ms"
          % (late_slots, sent, worst_late * 1000))
    sys.stdout.flush()
    time.sleep(0.6)


def main(gate=150.0):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)
    banner("p05 - throughput")
    enter_native(out)
    print("Press any KNOB once to start. Then WATCH rings 1-4")
    print("(first four of the top row) and note which phase looks bad.")
    sys.stdout.flush()
    with mido.open_input(in_name) as inp:
        wait_for_first_cc(inp, gate)
        for rate in RATES:
            run_rate(out, rate)
        leave_native(out)
    print("native mode OFF")
    print()
    print("ASK: at which rate did it start to look wrong?")
    return 0


if __name__ == "__main__":
    sys.exit(main(*[float(a) for a in sys.argv[1:2]]))
