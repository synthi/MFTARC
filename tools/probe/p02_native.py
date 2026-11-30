"""p02 - native mode input map: enter, log 20 s, verify aliveness.

Enters native mode, prints the instructions and WAITS for the first knob
touch, so the measurement window only starts when the operator is ready.
Reports the status byte (=> system channel), the CC numbers, the delta
values, the CC coverage per bucket, and runs a Universal Device Inquiry to
prove the firmware is still alive.

    python3 p02_native.py [seconds] [gate]
"""

import sys
import time

import mido

from common import (CC_ENC, CC_PRESS, CC_SIDE, SYS_CH, banner, classify,
                    enter_native, find_ports, identify, leave_native,
                    new_buckets, summarise, wait_for_first_cc)


def coverage(bucket, base, count):
    """CC numbers in base..base+count-1 that never produced an event."""
    seen = set(number for number, _ in bucket)
    return [base + i for i in range(count) if base + i not in seen]


def main(seconds=20.0, gate=200.0):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)

    banner("p02 - native mode input map (%.0f s)" % seconds)
    enter_native(out)
    print("native mode ON. Now, in any order:")
    print("  * turn EACH of the 16 knobs a quarter turn, some clockwise,")
    print("    some counter-clockwise (we need delta -1 and +1)")
    print("  * press EACH of the 16 knobs once")
    print("  * press the 6 SIDE buttons once")
    print("Leave the two bottom side buttons alone: they toggle native mode.")
    print("NOTE: the MFT goes dark when native mode starts. Expected.")
    print("The %.0f s window starts with the first touch." % seconds)
    sys.stdout.flush()

    buckets = new_buckets()
    channels = set()
    raw_events = 0
    with mido.open_input(in_name) as inp:
        first = wait_for_first_cc(inp, gate)
        pending = [first] if first is not None else []
        if first is None:
            print("no touch within %.0f s: starting the window anyway" % gate)
        started = time.time()
        while time.time() - started < seconds:
            batch = pending + list(inp.iter_pending())
            pending = []
            for msg in batch:
                raw_events += 1
                if msg.type != "control_change":
                    buckets["other"].append((-1, 0))
                    continue
                channels.add(msg.channel)
                buckets[classify(msg)].append((msg.control, msg.value))
            time.sleep(0.001)
        elapsed = time.time() - started
        alive_native = identify(out, inp, 0.8)
        leave_native(out)
        print("native mode OFF")
        alive_after = identify(out, inp, 0.8)

    print("inquiry while in native mode: %s"
          % (alive_native if alive_native else "NO REPLY"))
    print("inquiry after leaving native: %s"
          % (alive_after if alive_after else "NO REPLY"))
    print()
    print("raw messages: %d, CC channels seen: %s"
          % (raw_events, sorted(channels) or "none"))
    summarise(buckets, elapsed)
    print("  other  : %d events %s"
          % (len(buckets["other"]), buckets["other"][:8]))

    miss_twist = coverage(buckets["twist"], CC_ENC, 16)
    miss_press = coverage(buckets["press"], CC_PRESS, 16)
    miss_side = coverage(buckets["side"], CC_SIDE, 6)
    print()
    print("coverage (CCs never seen):")
    print("  twist  : %s" % (miss_twist or "complete"))
    print("  press  : %s" % (miss_press or "complete"))
    print("  side   : %s" % (miss_side or "complete"))

    deltas = {v - 64 for _, v in buckets["twist"]}
    checks = [
        ("all 16 twist CCs seen", not miss_twist),
        ("all 16 press CCs seen", not miss_press),
        ("all 6 side CCs seen", not miss_side),
        ("both directions seen (delta -1 and +1)", {-1, 1} <= deltas),
        ("firmware answers inquiry after native", alive_after is not None),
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
    sys.exit(main(*[float(a) for a in sys.argv[1:3]]))
