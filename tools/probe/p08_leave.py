"""p08 - leave native mode and confirm the normal banks come back.

    python3 p08_leave.py
"""

import sys
import time

import mido

from common import banner, enter_native, find_ports, leave_native


def main():
    in_name, out_name = find_ports()
    del in_name
    out = mido.open_output(out_name)

    banner("p08 - leave native mode")
    enter_native(out)
    time.sleep(1.0)
    print("native mode ON (rings show the default dot indicator)")
    time.sleep(1.0)
    leave_native(out)
    print("'leave native' sent")
    print()
    print("OBSERVE: the normal bank display is back (colours/animations),")
    print("         turning knobs sends the bank CCs again.")
    print("OBSERVE: no stuck ring, no frozen knob .......... PASS/FAIL")
    print()
    print("If the display did not come back, replug the MFT and rerun this")
    print("script: the device only resets its display on a fresh native")
    print("session, so re-entering and leaving fixes a stale frame.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
