"""p07 - batch limits: 16 indicator blocks in one SysEx, then 16 RGB blocks.

Checks that concatenated blocks work and that a 16-block message is accepted.
Minimum message size (header 4 + cmd 1 + blocks + F7) must stay <= 127 bytes.

    python3 p07_batch.py
"""

import sys
import time

import mido

from common import (HEADER, IND_BAR, banner, enter_native, find_ports,
                    leave_native, rgb_block, send_blocks, sysex,
                    indicator_block)


def message_size(blocks):
    return len(HEADER) + 1 + 5 * len(blocks) + 1


def main():
    in_name, out_name = find_ports()
    del in_name
    out = mido.open_output(out_name)

    banner("p07 - SysEx batching")
    enter_native(out)

    ind = [indicator_block(i, IND_BAR, 0, 0) for i in range(16)]
    rgb = [rgb_block(i, 127, 40, 0) for i in range(16)]
    print("16 indicator blocks -> %d-byte message" % message_size(ind))
    print("16 RGB blocks       -> %d-byte message" % message_size(rgb))
    if message_size(ind) > 127 or message_size(rgb) > 127:
        print("FAIL: message would exceed the 127-byte SysEx buffer")
        leave_native(out)
        return 1

    print("sending both; WATCH: all 16 rings become bars, all 16 knobs go orange")
    sys.stdout.flush()
    time.sleep(1.0)
    sysex(out, [0x01] + ind)
    time.sleep(0.5)
    sysex(out, [0x01] + rgb)

    input("press Enter once you have looked  ")
    print()
    print("OBSERVE: all 16 rings showed a bar ....... PASS/FAIL")
    print("OBSERVE: all 16 knob RGBs went orange ... PASS/FAIL")

    # leave the device clean
    send_blocks(out, [indicator_block(i, IND_BAR, 0, 0) for i in range(16)])
    send_blocks(out, [rgb_block(i, 0, 0, 0) for i in range(16)])
    leave_native(out)
    print("native mode OFF")
    return 0


if __name__ == "__main__":
    sys.exit(main())
