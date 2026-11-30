"""p10 - per-LED ring frames (needs the PATCHED firmware, fw/ring-frame.patch).

Block format:  F0 00 01 79 06 01 | 03 ii l0..l10 | F7
`ii` = knob index 0..15, `l0..l10` = LED level 0..127, LED 1 = ring minimum.

    python3 p10_ring_frame.py            # all phases, ring 1
    python3 p10_ring_frame.py --ring 4   # other rings for phases a-d

Phases: (a) all on, (b) single LED k, (c) ramp, (d) gaussian blob sweep,
(e) positional CC returns positional mode, (f) four rings at 60 Hz,
(g) turn a knob while frames are streaming.
"""

import math
import sys
import time

import mido

from common import (HEADER, banner, cc, enter_native, find_ports,
                    leave_native, ring_frame_block, sysex,
                    wait_for_first_cc)

HZ = 60.0


def frame(out, ring, levels):
    sysex(out, [0x01] + ring_frame_block(ring, levels))


def frames(out, rings_levels):
    blocks = []
    for ring, levels in rings_levels:
        blocks += ring_frame_block(ring, levels)
    sysex(out, [0x01] + blocks)


def tick(seconds, hz, fn):
    slot = 1.0 / hz
    started = time.monotonic()
    next_at = started
    n = 0
    worst = 0.0
    while time.monotonic() - started < seconds:
        fn(n * slot)
        n += 1
        next_at += slot
        delay = next_at - time.monotonic()
        if delay > 0:
            time.sleep(delay)
        else:
            worst = max(worst, -delay)
            next_at = time.monotonic()
    return n, worst


def blob(center, sigma=1.0):
    out = []
    for k in range(11):
        v = math.exp(-((k - center) ** 2) / (2.0 * sigma * sigma))
        out.append(int(127 * v))
    return out


def main(ring=0):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)

    banner("p10 - per-LED ring frames (patched firmware), ring %d" % (ring + 1))
    print("ring frame block size: %d bytes, message %d bytes"
          % (13, len(HEADER) + 1 + 13 + 1))
    enter_native(out)
    time.sleep(0.3)
    print("Press KNOB 1 once to start.")
    sys.stdout.flush()
    with mido.open_input(in_name) as inp_gate:
        wait_for_first_cc(inp_gate, 150.0)

    print("\n(a) all 11 LEDs at 127")
    frame(out, ring, [127] * 11)
    time.sleep(2.0)

    print("(b) single LED, k = 0..10")
    for k in range(11):
        levels = [0] * 11
        levels[k] = 127
        frame(out, ring, levels)
        time.sleep(0.5)

    print("(c) ramp l_k = k*12")
    frame(out, ring, [min(127, k * 12) for k in range(11)])
    time.sleep(2.0)

    print("(d) gaussian blob sweeping, 60 Hz, 10 s")
    n, worst = tick(10.0, HZ, lambda t: frame(out, ring, blob((t / 10.0) * 10.0)))
    print("    %d frames, worst lateness %.1f ms" % (n, worst * 1000))

    print("\n(e) positional CC on the same ring -> positional mode must return")
    cc(out, 64 + ring, 100)
    time.sleep(1.0)
    print("    OBSERVE: ring shows a blended-bar position, not the blob ... PASS/FAIL")
    frame(out, ring, [127] * 11)
    time.sleep(0.5)
    print("    OBSERVE: the frame came back after the positional CC ..... PASS/FAIL")

    rings = [0, 1, 2, 3]
    print("\n(f) four rings at 60 Hz, 10 s")
    n, worst = tick(10.0, HZ, lambda t: frames(out, [
        (r, blob((t / 10.0) * 10.0 + r * 2.5)) for r in rings]))
    print("    %d messages, worst lateness %.1f ms" % (n, worst * 1000))
    print("    OBSERVE: all four blobs move smoothly, no tearing ....... PASS/FAIL")

    print("\n(g) turn knob 1 while rings 2-4 stream frames, 10 s")
    deltas = []
    with mido.open_input(in_name) as inp:
        def stream(t):
            frames(out, [(r, blob((t * 10.0) % 10.0)) for r in rings[1:]])

        started = time.monotonic()
        slot = 1.0 / HZ
        next_at = started
        while time.monotonic() - started < 10.0:
            stream(time.monotonic() - started)
            for msg in inp.iter_pending():
                if msg.type == "control_change" and msg.control == 64:
                    deltas.append(msg.value - 64)
            next_at += slot
            delay = next_at - time.monotonic()
            if delay > 0:
                time.sleep(delay)
            else:
                next_at = time.monotonic()

    print("    deltas received: %d, total %+d ticks, |delta| %s"
          % (len(deltas), sum(deltas), sorted({abs(d) for d in deltas}) or "none"))
    print("    OBSERVE: no missed turns, frames stayed smooth .......... PASS/FAIL")

    cc(out, 64, 0)
    leave_native(out)
    print("\nnative mode OFF")
    return 0


if __name__ == "__main__":
    ring = 0
    if "--ring" in sys.argv:
        ring = int(sys.argv[sys.argv.index("--ring") + 1]) - 1
    sys.exit(main(ring))
