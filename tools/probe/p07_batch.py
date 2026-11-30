"""p07 - batch limits: 16 indicator blocks and 16 RGB blocks, one message each.

Fills all 16 rings and all 16 knob LEDs at once so a partial batch is
obvious. Restores the device in a finally block, so it always leaves native
mode even if the process is killed with SIGTERM.

    python3 p07_batch.py [gate]
"""

import signal
import sys
import time

import mido

from common import (HEADER, IND_BAR, banner, cc, enter_native, find_ports,
                    indicator_block, leave_native, rgb_block, sysex,
                    wait_for_first_cc)

FULL = 127


def message_size(blocks):
    return len(HEADER) + 1 + 5 * len(blocks) + 1


def flatten(blocks):
    flat = []
    for block in blocks:
        flat.extend(block)
    return flat


def _on_term(signum, frame):
    raise KeyboardInterrupt("signal %d" % signum)


def main(gate=120.0):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)
    banner("p07 - SysEx batching")
    signal.signal(signal.SIGTERM, _on_term)
    enter_native(out)
    try:
        ind = [indicator_block(i, IND_BAR, 0, 0) for i in range(16)]
        rgb = [rgb_block(i, 127, 40, 0) for i in range(16)]
        print("16 indicator blocks -> %d-byte message" % message_size(ind))
        print("16 RGB blocks       -> %d-byte message" % message_size(rgb))
        print("Press any knob once to start (this also wakes the MFT).")
        sys.stdout.flush()
        with mido.open_input(in_name) as inp:
            wait_for_first_cc(inp, gate)
        sysex(out, [0x01] + flatten(ind))
        for i in range(16):
            cc(out, 64 + i, FULL)
        time.sleep(0.3)
        sysex(out, [0x01] + flatten(rgb))
        print("DRAWN: 16 full rings + 16 orange knobs, holding 3 s")
        sys.stdout.flush()
        time.sleep(3.0)
    finally:
        for i in range(16):
            cc(out, 64 + i, 0)
        sysex(out, [0x01] + flatten([rgb_block(i, 0, 0, 0) for i in range(16)]))
        leave_native(out)
        print("native mode OFF (restored)")
    return 0


if __name__ == "__main__":
    sys.exit(main(*[float(a) for a in sys.argv[1:2]]))
