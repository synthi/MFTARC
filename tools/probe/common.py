"""Shared helpers for the mft_arc hardware probes.

Runs on the user's Mac with the Midi Fighter Twister plugged in (mido +
python-rtmidi). Nothing here talks to norns.

Channel convention: the firmware's "system channel 4" means status byte 0xB3,
which is mido channel index 3 (mido counts from 0). See lib/mft_proto.lua.

SysEx: mido strips F0/F7 from `data`, so a full frame is
    F0 00 01 79 06 <payload> F7   ->   sysex([0x00,0x01,0x79,0x06] + payload)
"""

import sys
import time

import mido

# --- protocol constants (lib/mft_proto.lua must match these) ---------------
MFT_NAME = "Midi Fighter Twister"
SYS_CH = 3                      # 0xB3 == MIDI channel 4, 1-based
HEADER = [0x00, 0x01, 0x79, 0x06]  # DJTT manufacturer id + MFT command 0x06
CMD_SET_NATIVE = 0x00
CMD_ENC_CONFIG = 0x01
SUB_INDICATOR = 0x00
SUB_RGB = 0x01
SUB_INPUT = 0x02
SUB_RING_FRAME = 0x03           # patched firmware only (fw/ring-frame.patch)
CC_ENC = 64                     # 64..79 twist, 80..95 press
CC_PRESS = 80
CC_SIDE = 96                    # 96..101 side buttons
IND_DOT, IND_BAR, IND_BLEND, IND_SPREAD = 0, 1, 2, 3
MAX_BLOCKS = 20                 # keep messages <= 100 bytes


def find_ports():
    """Return (input_name, output_name) for the MFT or exit with a clear error."""
    ins = [n for n in mido.get_input_names() if MFT_NAME in n]
    outs = [n for n in mido.get_output_names() if MFT_NAME in n]
    if not ins or not outs:
        print("FAIL: Midi Fighter Twister not found.")
        print("  inputs :", ins or mido.get_input_names())
        print("  outputs:", outs or mido.get_output_names())
        sys.exit(2)
    return ins[0], outs[0]


def open_out(name=None):
    return mido.open_output(name or find_ports()[1])


def open_in(name=None, callback=None):
    return mido.open_input(name or find_ports()[0], callback=callback)


def sysex(out, payload):
    """Send one MFT SysEx message. `payload` excludes F0/F7 and the 4-byte id."""
    if any(b > 0x7F for b in payload):
        raise ValueError("SysEx data byte > 0x7F: %r" % (payload,))
    out.send(mido.Message("sysex", data=HEADER + list(payload)))


def enter_native(out):
    sysex(out, [CMD_SET_NATIVE, 0x01])


def leave_native(out):
    sysex(out, [CMD_SET_NATIVE, 0x00])


def cc(out, number, value, channel=SYS_CH):
    out.send(mido.Message("control_change", channel=channel,
                          control=number, value=value))


def indicator_block(idx, kind=IND_BLEND, detent=0, detent_colour=0):
    return [SUB_INDICATOR, idx, kind, detent, detent_colour]


def rgb_block(idx, r, g, b):
    return [SUB_RGB, idx, r, g, b]


def input_block(idx, mode=0, max_step=0):
    return [SUB_INPUT, idx, mode, 0x00, max_step]


def ring_frame_block(idx, levels):
    """Per-LED levels (0..127) for one ring. Needs the patched firmware."""
    levels = list(levels)
    if len(levels) != 11:
        raise ValueError("ring frame needs exactly 11 levels")
    return [SUB_RING_FRAME, idx] + levels


def send_blocks(out, blocks, max_blocks=MAX_BLOCKS, max_bytes=100):
    """Send config blocks in as few messages as possible.

    Limits: <= max_blocks blocks and <= max_bytes of block data per message, so
    the SysEx frame (4 header + 1 cmd + blocks + F7) stays under the firmware's
    127-byte buffer.
    """
    chunk = []
    size = 0
    n = 0
    for block in blocks:
        if n and (n >= max_blocks or size + len(block) > max_bytes):
            sysex(out, [CMD_ENC_CONFIG] + chunk)
            chunk = []
            size = 0
            n = 0
        chunk.extend(block)
        size += len(block)
        n += 1
    if chunk:
        sysex(out, [CMD_ENC_CONFIG] + chunk)


def describe(msg):
    """One-line description of an incoming message."""
    if msg.type == "control_change":
        return "CC ch=%d num=%d val=%d" % (msg.channel, msg.control, msg.value)
    return msg.type


def summarise(buckets, seconds):
    """Print the CC summary used by the input probes."""
    twists = buckets["twist"]
    presses = buckets["press"]
    sides = buckets["side"]
    print("  twist  : %d events, CC %s, delta %s"
          % (len(twists), _range([c for c, _ in twists]),
             _range([v - 64 for _, v in twists])))
    print("  press  : %d events, CC %s, values %s"
          % (len(presses), _range([c for c, _ in presses]),
             sorted({v for _, v in presses})))
    print("  side   : %d events, CC %s, values %s"
          % (len(sides), _range([c for c, _ in sides]),
             sorted({v for _, v in sides})))
    print("  window : %.1f s" % seconds)


def _range(values):
    if not values:
        return "none"
    return "%d..%d" % (min(values), max(values))


def new_buckets():
    return {"twist": [], "press": [], "side": [], "other": []}


def classify(msg):
    """Map an incoming message to a bucket key, or None."""
    if msg.type != "control_change":
        return None
    if CC_ENC <= msg.control < CC_ENC + 16:
        return "twist"
    if CC_PRESS <= msg.control < CC_PRESS + 16:
        return "press"
    if CC_SIDE <= msg.control < CC_SIDE + 6:
        return "side"
    return "other"


def banner(title):
    print("=" * 60)
    print(title)
    print("=" * 60)


def sleep(seconds):
    time.sleep(seconds)


def wait_for_enter(prompt, seconds=3.0):
    """Wait for Enter when a human is present; otherwise pause briefly."""
    if sys.stdin.isatty():
        try:
            input(prompt)
            return
        except EOFError:
            pass
    print("%s(no tty: continuing after %.0f s)" % (prompt, seconds))
    time.sleep(seconds)


def wait_for_first_cc(inp, gate=180.0):
    """Block until the first incoming CC, so a human can read the prompt."""
    print("waiting for your first touch (max %.0f s) ..." % gate)
    sys.stdout.flush()
    deadline = time.monotonic() + gate
    while time.monotonic() < deadline:
        for msg in inp.iter_pending():
            if msg.type == "control_change":
                return msg
        time.sleep(0.002)
    return None


def identify(out, inp, timeout=1.0):
    """Universal Device Inquiry: proves the firmware is alive and replying."""
    out.send(mido.Message("sysex", data=[0x7E, 0x7F, 0x06, 0x01]))
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        for msg in inp.iter_pending():
            if (msg.type == "sysex" and len(msg.data) > 4
                    and msg.data[2] == 0x06):
                return list(msg.data)
        time.sleep(0.002)
    return None
