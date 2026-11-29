"""p03 - ring rendering: sweep knob 1 through positions 0..127 for each style.

WATCH KNOB 1 (top row, leftmost). 40 ms per step.
Per style the expected look is printed before the sweep.

    python3 p03_ring_sweep.py
"""

import sys
import time

import mido

from common import (IND_BAR, IND_BLEND, IND_DOT, IND_SPREAD, banner, cc,
                    enter_native, find_ports, leave_native, send_blocks,
                    indicator_block)

STEPS = [
    (IND_DOT, "dot: ONE led, quantised to 11 positions, pos 0 = ring off"),
    (IND_BAR, "bar: LEDs light up one by one, full ring at 127, pos 0 = off"),
    (IND_BLEND, "blended bar: like bar but the leading LED fades smoothly"),
    (IND_SPREAD, "spread: symmetric from the top LED outward, pos 0 = off"),
]


def sweep(out, kind, name):
    banner("type %d - %s" % (kind, name))
    send_blocks(out, [indicator_block(0, kind, 0, 0)])
    time.sleep(0.3)
    worst = 0.0
    slot = 0.040
    next_at = time.monotonic()
    for pos in range(0, 128):
        cc(out, 64, pos)
        next_at += slot
        delay = next_at - time.monotonic()
        if delay > 0:
            time.sleep(delay)
        else:
            worst = max(worst, -delay)
    print("  128 positions sent, worst lateness %.1f ms" % (worst * 1000))
    print("  OBSERVE: does it match the description above?")
    time.sleep(1.0)


def main():
    in_name, out_name = find_ports()
    del in_name
    out = mido.open_output(out_name)

    enter_native(out)
    print("native mode ON. Watch knob 1 (top-left).")
    time.sleep(0.5)
    for kind, name in STEPS:
        sweep(out, kind, name)

    print()
    print("OBSERVE and record in docs/probe-results.md:")
    print("  dot quantised to 11 positions ....... PASS/FAIL")
    print("  blended bar smooth (no visible steps)  PASS/FAIL")
    print("  spread symmetric about the top LED ... PASS/FAIL")
    print("  pos 0 turns the ring off ............. PASS/FAIL")
    cc(out, 64, 0)
    leave_native(out)
    print("native mode OFF")
    return 0


if __name__ == "__main__":
    sys.exit(main())
