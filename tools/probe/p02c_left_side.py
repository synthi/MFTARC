"""p02c - left side switch column, 12 s.

Completes the native mode CC map with the three LEFT side buttons only,
expected on CC 96, 97, 98 (top, middle, bottom).

    python3 p02c_left_side.py [seconds] [gate]
"""

import sys
import time

import mido

from common import (CC_SIDE, SYS_CH, banner, enter_native, find_ports,
                    identify, leave_native, wait_for_first_cc)


def main(seconds=12.0, gate=180.0):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)
    banner("p02c - left side column (%.0f s)" % seconds)
    enter_native(out)
    print("native mode ON. Press ONLY the three LEFT side buttons")
    print("(top, middle, bottom), one at a time. Nothing else.")
    print("The MFT is dark on purpose. Window starts with the first touch.")
    sys.stdout.flush()

    events = []
    seen = []
    channels = set()
    with mido.open_input(in_name) as inp:
        first = wait_for_first_cc(inp, gate)
        pending = [first] if first is not None else []
        started = time.time()
        while time.time() - started < seconds:
            batch = pending + list(inp.iter_pending())
            pending = []
            for msg in batch:
                if msg.type != "control_change":
                    continue
                events.append((msg.control, msg.value))
                channels.add(msg.channel)
                if msg.control not in seen:
                    seen.append(msg.control)
            time.sleep(0.001)
        alive = identify(out, inp, 0.8)
        leave_native(out)
    print("native mode OFF")
    print("events : %s" % (events,))
    print("CCs    : %s" % sorted(seen))
    print("chans  : %s" % sorted(channels))
    expect = [CC_SIDE, CC_SIDE + 1, CC_SIDE + 2]
    ok_map = sorted(seen) == expect
    print()
    print("%s  left column on CC %s" % ("PASS" if ok_map else "FAIL", expect))
    print("%s  all on 0xB%d" % ("PASS" if channels == {SYS_CH} else "FAIL", SYS_CH))
    print("%s  firmware alive after native" % ("PASS" if alive else "FAIL"))
    return 0 if ok_map and channels == {SYS_CH} and alive else 1


if __name__ == "__main__":
    sys.exit(main(*[float(a) for a in sys.argv[1:3]]))
