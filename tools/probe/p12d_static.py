"""p12d_static.py - static frame in native mode, then no host client at all.

Draws one frame, enters native mode, closes the MIDI port and exits. The panel
is then alone with a static picture and an idle timer that nothing can reset.
Watch the white rings: they must go dark one minute after the frame is drawn.

    python3 p12d_static.py          # set it up, then watch
    python3 p12d_static.py leave    # native mode off again
"""

import sys
import time

import mido

from common import (banner, enter_native, find_ports, leave_native,
                    ring_frame_block, sysex)

LEVELS = [0, 0, 127, 0, 0, 127, 0, 0, 127, 0, 40]


def frame():
    return [0x01] + ring_frame_block(0, LEVELS)


def main(argv):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)
    if argv and argv[0] == "leave":
        banner("p12d - native mode off")
        leave_native(out)
        time.sleep(0.5)
        out.close()
        print("native mode OFF")
        return 0
    banner("p12d - static frame in native mode, then no host at all")
    enter_native(out)
    sysex(out, frame())
    time.sleep(1.0)
    out.close()
    print("native mode is ON and the frame is drawn (3 markers + dim dot).")
    print("The MIDI port is CLOSED now, so no host client exists.")
    print("Do not touch the panel. Watch the white rings for 90 s:")
    print("  dark at ~60 s -> native mode sleeps")
    print("  still lit at 90 s -> native mode never sleeps")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
