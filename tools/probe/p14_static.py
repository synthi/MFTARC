"""p14_static.py - does a static ring frame still draw after a streaming burst?

p13 phase B sent static frames every 2.5 s after 24 s of 60 fps streaming and
the ring did not change. p11 sent static frames every 1.5 s with no streaming
before and they did draw. This probe isolates the difference.

ring 1 only. Two fixed dots (LED 0 at 127, LED 2 at 96) in phases A, C, D.
    A: static, 2 Hz, 4 s        (baseline)
    B: comet, 60 Hz, 6 s        (streaming burst)
    C: static, 60 Hz, 3 s       (does continuous traffic draw?)
    D: static, 2 Hz, 4 s        (the p13 failure case)

    python3 p14_static.py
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
DOTS = [127, 0, 96] + [0] * 8


def comet(head_deg, tail_deg=90.0, gamma=2.0):
    levels = []
    for k in range(N):
        d = (head_deg - k * STEP) % 360.0
        v = 0.0 if d > tail_deg else 127.0 * (1.0 - d / tail_deg) ** gamma
        levels.append(int(round(v)))
    return levels


def frame(levels):
    return [0x01] + ring_frame_block(0, levels)


def stream(out, seconds, levels_fn):
    t0 = time.monotonic()
    n = 0
    while True:
        t = time.monotonic() - t0
        if t >= seconds:
            break
        sysex(out, frame(levels_fn(t)))
        n += 1
        ahead = t0 + n / FPS - time.monotonic()
        if ahead > 0:
            time.sleep(ahead)
    return n


def _on_term(signum, frame_):
    raise KeyboardInterrupt("signal %d" % signum)


def static(out, seconds, hz=2.0):
    n = 0
    t0 = time.monotonic()
    while time.monotonic() - t0 < seconds:
        sysex(out, frame(DOTS))
        n += 1
        time.sleep(1.0 / hz)
    return n


def main(gate=150.0):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)
    banner("p14 - static frame before and after a streaming burst")
    signal.signal(signal.SIGTERM, _on_term)
    enter_native(out)
    try:
        with mido.open_input(in_name) as inp:
            print("Press KNOB 1 once to start.")
            sys.stdout.flush()
            wait_for_first_cc(inp, gate)
            print("(A) static 2 Hz, 4 s")
            sys.stdout.flush()
            static(out, 4.0)
            print("(B) comet 60 Hz, 6 s")
            sys.stdout.flush()
            stream(out, 6.0, lambda t: comet(360.0 * t / 2.0))
            print("(C) static 60 Hz, 3 s")
            sys.stdout.flush()
            stream(out, 3.0, lambda t: DOTS)
            print("(D) static 2 Hz, 4 s")
            sys.stdout.flush()
            static(out, 4.0)
            print("done")
    finally:
        leave_native(out)
        print("native mode OFF (bank display restored)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
