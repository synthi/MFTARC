"""Hardware-free checks for common.py (SysEx batching limits).

    python3 test_common.py        # prints PASS/FAIL, exit code 0/1
"""

import common


class FakeOut:
    def __init__(self):
        self.msgs = []

    def send(self, msg):
        self.msgs.append(msg)


def check(name, blocks, block_size, expect_blocks, expect_frames):
    out = FakeOut()
    common.send_blocks(out, blocks)
    frames = [len(m.data) + 2 for m in out.msgs]      # mido data excludes F0/F7
    counts = [(len(m.data) - 5) // block_size for m in out.msgs]
    ok = (counts == expect_blocks and frames == expect_frames
          and all(f <= 127 for f in frames)
          and sum(counts) == len(blocks))
    print("%-4s %-16s blocks=%s frames=%s" % ("PASS" if ok else "FAIL", name,
                                              counts, frames))
    return ok


def main():
    ok = True
    ok &= check("16 indicator",
                [common.indicator_block(i, 2, 0, 0) for i in range(16)], 5,
                [16], [87])
    ok &= check("16 rgb",
                [common.rgb_block(i, 127, 0, 0) for i in range(16)], 5,
                [16], [87])
    ok &= check("16 ring frames",
                [common.ring_frame_block(i, [127] * 11) for i in range(16)], 13,
                [7, 7, 2], [98, 98, 33])
    ok &= check("1 block", [common.indicator_block(0)], 5, [1], [12])
    ok &= check("0 blocks", [], 5, [], [])

    # enter-native frame must match the brief byte for byte
    out = FakeOut()
    common.sysex(out, [0x00, 0x01])
    got = [0xF0] + list(out.msgs[0].data) + [0xF7]
    want = [0xF0, 0x00, 0x01, 0x79, 0x06, 0x00, 0x01, 0xF7]
    print("%-4s enter-native frame = %s" % ("PASS" if got == want else "FAIL", got))
    ok &= got == want

    print("\nPASS" if ok else "\nFAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
