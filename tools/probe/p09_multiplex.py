"""p09 - OPTIONAL: fake K dots on one ring by time-multiplexing the position.

Dots are drawn one at a time, cycling through positions. At high frame rates
they may fuse into K dots, or they may flicker.

    python3 p09_multiplex.py [K] [frames-per-second]

    K = 2, 3 or 4 dots; default 3. Rate default 120 frames/s (60..300).
"""

import sys
import time

import mido

from common import (IND_DOT, banner, cc, enter_native, find_ports,
                    leave_native, send_blocks, indicator_block)

LEDS = 11
POS_PER_LED = 127.0 / LEDS


def led_position(index):
    """Position that renders the dot on LED `index` (0..10). 0 would be off."""
    return max(1, min(127, int((index + 0.5) * POS_PER_LED)))


def main(k=3, rate=120.0, seconds=10.0):
    in_name, out_name = find_ports()
    del in_name
    out = mido.open_output(out_name)

    banner("p09 - multiplexing %d dots at %.0f frames/s" % (k, rate))
    enter_native(out)
    send_blocks(out, [indicator_block(0, IND_DOT, 0, 0)])

    targets = [led_position(int(i * LEDS / k)) for i in range(k)]
    print("LED targets: %s" % targets)
    print("each dot is refreshed %.1f times per second" % (rate / k))
    print("WATCH KNOB 1 for %.0f s" % seconds)
    sys.stdout.flush()

    slot = 1.0 / rate
    started = time.monotonic()
    next_at = started
    frame = 0
    worst_late = 0.0
    while time.monotonic() - started < seconds:
        cc(out, 64, targets[frame % k])
        frame += 1
        next_at += slot
        delay = next_at - time.monotonic()
        if delay > 0:
            time.sleep(delay)
        else:
            worst_late = max(worst_late, -delay)
            next_at = time.monotonic()

    print()
    print("%d frames sent, achieved %.1f/s, worst lateness %.1f ms"
          % (frame, frame / (time.monotonic() - started), worst_late * 1000))
    print("OBSERVE: do you see %d distinct dots, or one flickering dot?" % k)
    print("OBSERVE: brightness compared with a single static dot?")

    cc(out, 64, 0)
    leave_native(out)
    print("native mode OFF")
    return 0


if __name__ == "__main__":
    args = [float(a) for a in sys.argv[1:3]]
    if len(args) == 2:
        sys.exit(main(int(args[0]), args[1]))
    if len(args) == 1:
        sys.exit(main(int(args[0])))
    sys.exit(main())
