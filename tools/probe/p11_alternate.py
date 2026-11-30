"""p11 - alternate raw frames and positional CC on ring 1, four times.

Proves the two modes coexist: frame (bright blob in the centre) then
positional (full ring), 1.5 s each. Ends by leaving native mode.

    python3 p11_alternate.py
"""

import signal
import sys
import time

import mido

from common import (banner, cc, enter_native, find_ports, leave_native,
                    ring_frame_block, sysex, wait_for_first_cc)

BLOB = [0, 0, 6, 25, 70, 127, 70, 25, 6, 0, 0]


def _on_term(signum, frame_):
    raise KeyboardInterrupt("signal %d" % signum)


def main(gate=150.0, cycles=4, hold=1.5):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)
    banner("p11 - alternate frame / positional on ring 1")
    signal.signal(signal.SIGTERM, _on_term)
    enter_native(out)
    try:
        with mido.open_input(in_name) as inp:
            print("Press KNOB 1 once to start.")
            sys.stdout.flush()
            wait_for_first_cc(inp, gate)
            for i in range(cycles):
                sysex(out, [0x01] + ring_frame_block(0, BLOB))
                print("cycle %d: BLOB (bright centre, dim edges)" % (i + 1))
                sys.stdout.flush()
                time.sleep(hold)
                cc(out, 64, 127)
                print("cycle %d: FULL RING (positional)" % (i + 1))
                sys.stdout.flush()
                time.sleep(hold)
    finally:
        cc(out, 64, 0)
        leave_native(out)
        print("native mode OFF (restored)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
