"""p04 - keep redrawing a ring at 100 Hz while the user turns the same knob.

Question: does the ring keep following host updates during rotation, and does
the host still receive every detent tick?

    python3 p04_live_turn.py [seconds]
"""

import math
import sys
import time

import mido

from common import (IND_BLEND, banner, cc, enter_native, find_ports,
                    leave_native, send_blocks, indicator_block)

PERIOD = 1.5          # seconds per side-to-side sweep
RATE = 100.0          # position updates per second


def main(seconds=12.0):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)

    banner("p04 - live redraw at %.0f Hz for %.0f s" % (RATE, seconds))
    enter_native(out)
    send_blocks(out, [indicator_block(0, IND_BLEND, 0, 0)])
    time.sleep(0.3)
    print("Turn knob 1 continuously while the ring sweeps by itself.")
    print("Look for: ring never freezes, no visible stutter.")
    sys.stdout.flush()

    slot = 1.0 / RATE
    started = time.monotonic()
    next_at = started
    sent = 0
    worst_late = 0.0
    deltas = []
    timeout = 0

    with mido.open_input(in_name) as inp:
        while time.monotonic() - started < seconds:
            now = time.monotonic()
            phase = (now - started) / PERIOD
            value = int(64 + 63 * math.sin(2 * math.pi * phase))
            cc(out, 64, max(0, min(127, value)))
            sent += 1

            for msg in inp.iter_pending():
                if msg.type == "control_change" and msg.control == 64:
                    deltas.append(msg.value - 64)

            next_at += slot
            delay = next_at - time.monotonic()
            if delay > 0:
                time.sleep(delay)
            else:
                worst_late = max(worst_late, -delay)
                timeout += 1
                next_at = time.monotonic()

    leave_native(out)

    elapsed = time.monotonic() - started
    print()
    print("positions sent : %d (%.1f/s)" % (sent, sent / elapsed))
    print("late slots     : %d, worst %.1f ms" % (timeout, worst_late * 1000))
    print("twist events   : %d, |delta| %s"
          % (len(deltas), sorted({abs(d) for d in deltas}) or "none"))
    print("net turn       : %d ticks" % sum(deltas))
    print()
    print("OBSERVE: ring kept following during the turn ... PASS/FAIL")
    print("OBSERVE: every detent heard arrived (no gaps) ... PASS/FAIL")
    return 0


if __name__ == "__main__":
    sys.exit(main(*[float(a) for a in sys.argv[1:2]]))
