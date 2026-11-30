"""p13_contrast.py - how bright can a moving element be before it hides the
fixed markers?

All four rings carry three fixed markers at 127 (LEDs 0, 3 and 8 = 12, 3 and
9 o clock). On top of them a comet with peak 112 / 96 / 80 / 64 (88 / 76 / 63 /
50 percent of full scale) sweeps clockwise at 3.2 s per revolution, phased so
the four heads never line up. Levels combine with max(), so a marker always
stays at 127: the question is only whether it still reads as a marker while
the comet crosses it.

    python3 p13_contrast.py [seconds]
"""

import signal
import sys
import time

import mido

from common import (banner, enter_native, find_ports, leave_native,
                    ring_frame_block, sysex, wait_for_first_cc)

N = 11
STEP = 360.0 / N
FPS = 60.0
MARKERS = {0: 127, 3: 127, 8: 127}
PEAKS = (112, 96, 80, 64)
OFFSETS = (0.0, 90.0, 180.0, 270.0)
PERIOD = 3.2


def comet(head_deg, peak, tail_deg=126.0, gamma=2.0):
    """Fixed markers at 127, comet of the given peak on top, combined with max()."""
    levels = []
    for k in range(N):
        d = (head_deg - k * STEP) % 360.0
        v = 0.0 if d > tail_deg else peak * (1.0 - d / tail_deg) ** gamma
        levels.append(max(MARKERS.get(k, 0), int(round(v))))
    return levels


def ladder(out, hold=2.5):
    """Static reference: LED 0 pinned at 127, a spot on LED 2 stepping down."""
    steps = (112, 96, 80, 64, 48, 32, 20, 12)
    print("ladder: LED 0 = 127 fixed, LED 2 parked at 112..12")
    for v in steps:
        row = [0] * N
        row[0] = 127
        row[2] = v
        sysex(out, [0x01] + ring_frame_block(0, row))
        print("  parked %3d next to 127" % v)
        sys.stdout.flush()
        time.sleep(hold)


def _on_term(signum, frame_):
    raise KeyboardInterrupt("signal %d" % signum)


def main(seconds=24.0, gate=150.0):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)
    banner("p13 - marker contrast, peaks 112/96/80/64 at %.1f s per turn" % PERIOD)
    signal.signal(signal.SIGTERM, _on_term)
    enter_native(out)
    try:
        with mido.open_input(in_name) as inp:
            print("Press KNOB 1 once to start.")
            sys.stdout.flush()
            wait_for_first_cc(inp, gate)
            t0 = time.monotonic()
            n = 0
            worst = 0.0
            while True:
                t = time.monotonic() - t0
                if t >= seconds:
                    break
                frame = [0x01]
                for i in range(4):
                    head = 360.0 * t / PERIOD + OFFSETS[i]
                    frame += ring_frame_block(i, comet(head, PEAKS[i]))
                sysex(out, frame)
                n += 1
                ahead = t0 + n / FPS - time.monotonic()
                if ahead > 0:
                    time.sleep(ahead)
                else:
                    worst = max(worst, -ahead)
            ladder(out)
            print("%d frames, %.1f s, worst lateness %.1f ms"
                  % (n, time.monotonic() - t0, worst * 1000.0))
    finally:
        leave_native(out)
        print("native mode OFF (bank display restored)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
