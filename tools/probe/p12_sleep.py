"""p12_sleep.py - does host MIDI wake the panel, and does a keepalive hold it?

Needs the keepalive firmware (fw/native-keepalive.patch) and Sleep at 1 min in
the Midi Fighter Utility (field 36 = 1, check with p12c_config.py). Watch the
white rings: asleep means the rings are dark and the RGB LEDs run their wave.

Phases, with a timestamp for each step. The silent windows are 120 s, i.e. twice
the timeout, so the asleep state stays visible for a full minute:
  1. draw a static frame, then stay silent 120 s  -> dark from ~60 s
  2. resend the SAME frame once                   -> should wake, no flicker
  3. resend it every 5 s for 90 s                 -> should never sleep
  4. stay silent 120 s                            -> dark again from ~60 s
  5. send one frame                               -> should wake again

    python3 p12_sleep.py
"""

import signal
import sys
import time

import mido

from common import (banner, enter_native, find_ports, leave_native,
                    ring_frame_block, sysex, wait_for_first_cc)

N = 11
LEVELS = [0, 0, 127, 0, 0, 127, 0, 0, 127, 0, 40]


def frame():
    """Same picture every time: three markers at 9/12/3h plus a dim dot at 5h."""
    return [0x01] + ring_frame_block(0, LEVELS)


def say(text):
    print("[%6.1f s] %s" % (time.monotonic() - T0[0], text))
    sys.stdout.flush()


T0 = [0.0]


def _on_term(signum, frame_):
    raise KeyboardInterrupt("signal %d" % signum)


def main(gate=150.0, sleep_wait=120.0, keepalive_s=5.0, hold_s=90.0,
         quiet_s=120.0):
    in_name, out_name = find_ports()
    out = mido.open_output(out_name)
    banner("p12 - sleep, wake on host MIDI, keepalive")
    signal.signal(signal.SIGTERM, _on_term)
    enter_native(out)
    try:
        with mido.open_input(in_name) as inp:
            print("Press KNOB 1 once to start.")
            sys.stdout.flush()
            wait_for_first_cc(inp, gate)
            T0[0] = time.monotonic()
            sysex(out, frame())
            say("frame drawn: 3 markers + dim dot at 5h")
            say("silent for %.0f s -> the panel should sleep" % sleep_wait)
            time.sleep(sleep_wait)
            say("resend the SAME frame once -> should wake, no flicker")
            sysex(out, frame())
            time.sleep(2.0)
            say("keepalive every %.0f s for %.0f s" % (keepalive_s, hold_s))
            end = time.monotonic() + hold_s
            n = 0
            while time.monotonic() < end:
                time.sleep(keepalive_s)
                sysex(out, frame())
                n += 1
                say("keepalive %d" % n)
            say("traffic stops for %.0f s -> should sleep again" % quiet_s)
            time.sleep(quiet_s)
            say("one frame -> should wake again")
            sysex(out, frame())
            time.sleep(2.0)
    finally:
        leave_native(out)
        say("native mode OFF (bank display restored)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
