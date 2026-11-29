"""p02 - enter native mode and log every incoming message for 20 s.

The user turns knobs, presses knobs and presses side buttons.
Reports: status byte (=> system channel), CC numbers, delta values.

    python3 p02_native.py [seconds]
"""

import sys
import time

import mido

from common import (CC_ENC, CC_PRESS, CC_SIDE, SYS_CH, banner, classify,
                    enter_native, find_ports, leave_native, new_buckets,
                    summarise)


def main(seconds=20.0):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)

    banner("p02 - native mode input map (%.0f s)" % seconds)
    enter_native(out)
    print("native mode ON. Now: turn every knob, press every knob,")
    print("press the 6 side buttons (any order). Leave the two bottom side")
    print("buttons alone: they toggle native mode.")
    sys.stdout.flush()

    buckets = new_buckets()
    channels = set()
    raw_events = 0
    started = time.time()
    with mido.open_input(in_name) as inp:
        while time.time() - started < seconds:
            for msg in inp.iter_pending():
                raw_events += 1
                kind = classify(msg)
                if msg.type == "control_change":
                    channels.add(msg.channel)
                if kind == "twist":
                    buckets["twist"].append((msg.control, msg.value))
                elif kind in ("press", "side"):
                    buckets[kind].append((msg.control, msg.value))
                else:
                    buckets["other"].append((msg.control, msg.value))
            time.sleep(0.001)
    elapsed = time.time() - started

    leave_native(out)
    print("native mode OFF")
    print()
    print("raw messages: %d, CC channels seen: %s"
          % (raw_events, sorted(channels) or "none"))
    summarise(buckets, elapsed)
    print("  other  : %d events %s"
          % (len(buckets["other"]), buckets["other"][:8]))

    checks = [
        ("status byte is 0xB%d (system channel)" % SYS_CH,
         channels == {SYS_CH}),
        ("twist CCs in %d..%d" % (CC_ENC, CC_ENC + 15),
         all(CC_ENC <= c < CC_ENC + 16 for c, _ in buckets["twist"])),
        ("press CCs in %d..%d" % (CC_PRESS, CC_PRESS + 15),
         all(CC_PRESS <= c < CC_PRESS + 16 for c, _ in buckets["press"])),
        ("side CCs in %d..%d" % (CC_SIDE, CC_SIDE + 5),
         all(CC_SIDE <= c < CC_SIDE + 6 for c, _ in buckets["side"])),
        ("no traffic outside 64..101", not buckets["other"]),
    ]
    print()
    for label, ok in checks:
        print("%s  %s" % ("PASS" if ok else "FAIL", label))
    return 0 if all(ok for _, ok in checks) else 1


if __name__ == "__main__":
    sys.exit(main(*[float(a) for a in sys.argv[1:2]]))
