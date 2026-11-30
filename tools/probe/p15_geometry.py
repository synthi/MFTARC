"""p15_geometry.py - measure the ring geometry instead of assuming it.

Lights one LED at a time, index 0..10, 1.5 s each, then the three markers the
mod wants pinned. Geometry under test, reported by the operator:

    LED k sits at 210 + 30*k degrees clockwise from 12 o clock
    LED 0 = 7h, 2 = 9h, 5 = 12h, 8 = 3h, 10 = 5h
    11 LEDs, 30 deg apart, a 60 deg gap at the bottom (6h is empty)

    python3 p15_geometry.py
"""

import signal
import sys
import time

import mido

from common import (banner, enter_native, find_ports, leave_native,
                    ring_frame_block, sysex, wait_for_first_cc)

N = 11
CLOCK = ("7h", "8h", "9h", "10h", "11h", "12h", "1h", "2h", "3h", "4h", "5h")
MARKERS = (2, 5, 8)


def frame(levels):
    return [0x01] + ring_frame_block(0, levels)


def _on_term(signum, frame_):
    raise KeyboardInterrupt("signal %d" % signum)


def main(gate=150.0, hold=1.5):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)
    banner("p15 - ring geometry, one LED at a time")
    signal.signal(signal.SIGTERM, _on_term)
    enter_native(out)
    try:
        with mido.open_input(in_name) as inp:
            print("Press KNOB 1 once to start.")
            sys.stdout.flush()
            wait_for_first_cc(inp, gate)
            for k in range(N):
                row = [0] * N
                row[k] = 127
                sysex(out, frame(row))
                print("  LED %2d -> %s" % (k, CLOCK[k]))
                sys.stdout.flush()
                time.sleep(hold)
            row = [0] * N
            for k in MARKERS:
                row[k] = 127
            sysex(out, frame(row))
            print("markers LED 2, 5, 8 (9h, 12h, 3h), 4 s")
            sys.stdout.flush()
            time.sleep(4.0)
    finally:
        leave_native(out)
        print("native mode OFF (bank display restored)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
