"""p12b_wait.py - does this unit sleep at all? It sends nothing at all.

No native mode, no SysEx, no CC out, the output port is never even opened. It
only listens for one knob press (which is what resets the idle timer) and then
counts 90 s so the operator can watch the panel in normal mode.

With Sleep = 1 min the rings must go dark around 60 s.

    python3 p12b_wait.py [seconds]
"""

import sys
import time

import mido

from common import banner, find_ports, wait_for_first_cc


def main(total=90.0, gate=180.0):
    in_name, _ = find_ports()
    banner("p12b - sleep with no host traffic at all")
    with mido.open_input(in_name) as inp:
        print("Press KNOB 1 once to mark t=0, then do not touch anything.")
        sys.stdout.flush()
        wait_for_first_cc(inp, gate)
        t0 = time.monotonic()
        print("[  0.0 s] watching, nothing is being sent")
        print("          rings must go dark near 60 s with Sleep = 1 min")
        sys.stdout.flush()
        while True:
            el = time.monotonic() - t0
            if el >= total:
                break
            print("[%5.1f s] %2.0f s left" % (el, total - el))
            sys.stdout.flush()
            time.sleep(10.0)
    print("done - did the rings go dark, and when?")
    return 0


if __name__ == "__main__":
    sys.exit(main())
