"""showcase.py - 25 s of three independent rings at 60 fps.

ring 1 (knob 1): comet, one revolution every 4.00 s, long tail (60% of ring)
ring 2 (knob 2): comet, one revolution every 2.45 s, short tail (18%)
ring 3 (knob 3): fixed markers at 12, 3 and 9 o clock, plus a gaussian blob
                 travelling 0 -> 270 deg clockwise and back, 6 s per leg

Geometry: LED k sits at k * 360/11 degrees clockwise from 12 o clock.
Needs the ring-frame firmware patch (sub-block 0x03).

    python3 showcase.py [seconds]
"""

import math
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


def comet(head_deg, tail_deg, gamma=2.0):
    """Bright head at head_deg, tail fading behind it (clockwise)."""
    levels = []
    for k in range(N):
        d = (head_deg - k * STEP) % 360.0
        v = 0.0 if d > tail_deg else 127.0 * (1.0 - d / tail_deg) ** gamma
        levels.append(int(round(v)))
    return levels


def blob(centre_deg, sigma_deg=22.0):
    """Gaussian bump on top of the fixed markers: sharp peak, soft shoulders."""
    levels = []
    for k in range(N):
        d = (k * STEP - centre_deg + 180.0) % 360.0 - 180.0
        v = 127.0 * math.exp(-0.5 * (d / sigma_deg) ** 2)
        levels.append(max(MARKERS.get(k, 0), int(round(v))))
    return levels


def _on_term(signum, frame_):
    raise KeyboardInterrupt("signal %d" % signum)


def main(seconds=25.0, gate=150.0):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)
    banner("showcase - 3 rings, %.0f s, %.0f fps" % (seconds, FPS))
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
                leg = (t % 12.0) / 6.0
                f = leg if leg <= 1.0 else 2.0 - leg
                sysex(out, [0x01]
                      + ring_frame_block(0, comet(360.0 * t / 4.00, 216.0))
                      + ring_frame_block(1, comet(360.0 * t / 2.45, 65.0))
                      + ring_frame_block(2, blob(270.0 * f)))
                n += 1
                ahead = t0 + n / FPS - time.monotonic()
                if ahead > 0:
                    time.sleep(ahead)
                else:
                    worst = max(worst, -ahead)
            print("%d frames, %.1f s, worst lateness %.1f ms"
                  % (n, time.monotonic() - t0, worst * 1000.0))
    finally:
        leave_native(out)
        print("native mode OFF (bank display restored)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
