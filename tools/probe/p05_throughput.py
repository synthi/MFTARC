"""p05 - throughput: drive 4 rings at 30/60/120/250 messages per second.

Reports the real send rate and timing jitter; the user reports flicker/lag.

    python3 p05_throughput.py
"""

import math
import sys
import time

import mido

from common import (IND_BLEND, banner, cc, enter_native, find_ports,
                    leave_native, send_blocks, indicator_block)

RATES = (30, 60, 120, 250)
DURATION = 5.0


def run_rate(out, rate):
    banner("%d msg/s total over 4 rings, %.0f s" % (rate, DURATION))
    send_blocks(out, [indicator_block(i, IND_BLEND, 0, 0) for i in range(4)])
    time.sleep(0.2)

    slot = 1.0 / rate
    started = time.monotonic()
    next_at = started
    sent = 0
    worst_late = 0.0
    late_slots = 0
    t = 0.0
    positions = [0, 0, 0, 0]

    while True:
        now = time.monotonic()
        elapsed = now - started
        if elapsed >= DURATION:
            break
        ring = sent % 4
        # each ring sweeps at its own phase so all four keep changing
        positions[ring] = int(64 + 63 * math.sin(
            2 * math.pi * (t + ring * 0.25)))
        cc(out, 64 + ring, max(0, min(127, positions[ring])))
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
    print("  OBSERVE: flicker, tearing or lag? note it.")
    time.sleep(0.5)


def main():
    in_name, out_name = find_ports()
    del in_name
    out = mido.open_output(out_name)

    banner("p05 - throughput")
    enter_native(out)
    for rate in RATES:
        run_rate(out, rate)
    leave_native(out)
    print("native mode OFF")
    print()
    print("OBSERVE: at which rate does it start to look wrong?")
    return 0


if __name__ == "__main__":
    sys.exit(main())
