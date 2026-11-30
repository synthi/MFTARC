"""p03 - ring rendering: sweep knob 1 through 0..127 for each style.

WATCH THE RING OF KNOB 1 (top-left). 40 ms per step, ~5 s per style.
Press knob 1 once to start, then do not touch anything.

    python3 p03_ring_sweep.py [gate]
"""

import sys
import time

import mido

from common import (IND_BAR, IND_BLEND, IND_DOT, IND_SPREAD, banner, cc,
                    enter_native, find_ports, indicator_block, leave_native,
                    send_blocks, wait_for_first_cc)

STEPS = [
    (IND_DOT, "dot", "ONE led only, jumping in 11 steps, no sliding"),
    (IND_BAR, "bar", "leds light one by one, full ring at 127"),
    (IND_BLEND, "blended bar", "like bar but the leading led fades smoothly"),
    (IND_SPREAD, "spread", "symmetric, grows from the top led to both sides"),
]


def sweep(out, kind, name, note):
    banner("type %d - %s: %s" % (kind, name, note))
    send_blocks(out, [indicator_block(0, kind, 0, 0)])
    time.sleep(0.4)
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
    print("  128 positions in %.1f s, worst lateness %.1f ms"
          % (128 * slot, worst * 1000))
    sys.stdout.flush()
    time.sleep(1.2)


def main(gate=150.0):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)
    banner("p03 - ring sweep on knob 1")
    enter_native(out)
    print("native mode ON. The MFT goes dark: expected.")
    print("Press KNOB 1 (top-left) once to start, then do not touch.")
    sys.stdout.flush()
    with mido.open_input(in_name) as inp:
        wait_for_first_cc(inp, gate)
        for kind, name, note in STEPS:
            sweep(out, kind, name, note)
        cc(out, 64, 0)
        time.sleep(1.0)
        leave_native(out)
    print("native mode OFF")
    print()
    print("ANSWER these, yes or no:")
    print("  1. dot: one single led, jumping in 11 steps ......... ?")
    print("  2. bar: leds fill up one by one .................... ?")
    print("  3. blended bar: smooth edge, no visible steps ...... ?")
    print("  4. spread: symmetric from the top led .............. ?")
    print("  5. at position 0 the ring is fully off ............. ?")
    return 0


if __name__ == "__main__":
    sys.exit(main(*[float(a) for a in sys.argv[1:2]]))
