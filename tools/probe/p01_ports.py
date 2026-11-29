"""p01 - list MIDI ports and locate the Midi Fighter Twister.

    python3 p01_ports.py
"""

import sys

import mido

from common import MFT_NAME


def main():
    ins = mido.get_input_names()
    outs = mido.get_output_names()

    print("inputs:")
    for name in ins:
        print("  " + name)
    print("outputs:")
    for name in outs:
        print("  " + name)

    mft_in = [n for n in ins if MFT_NAME in n]
    mft_out = [n for n in outs if MFT_NAME in n]

    print()
    print("MFT inputs : %s" % (mft_in or "NOT FOUND"))
    print("MFT outputs: %s" % (mft_out or "NOT FOUND"))

    ok = bool(mft_in) and bool(mft_out)
    print("PASS" if ok else "FAIL: device not visible to CoreMIDI")
    return 0 if ok else 2


if __name__ == "__main__":
    sys.exit(main())
