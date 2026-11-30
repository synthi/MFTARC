"""p12c_config.py - ask the device what it actually has in EEPROM.

Sends the global config pull request (SysEx command 0x02, request flag 0) and
decodes the response. Field 36 is the sleep timeout index into
sleep_timeout_map = {0, 1, 3, 5, 10, 20, 30, 60} minutes, so index 0 means the
panel never sleeps however long the host stays quiet.

    python3 p12c_config.py
"""

import sys
import time

import mido

from common import banner, find_ports

SLEEP_TIMEOUT_MAP = (0, 1, 3, 5, 10, 20, 30, 60)
FIELD_NAMES = {
    1: "side_is_banked", 2: "side_sw_1", 3: "side_sw_2", 4: "side_sw_3",
    5: "side_sw_4", 6: "side_sw_5", 7: "side_sw_6", 8: "super_knob_start",
    9: "super_knob_end", 31: "rgb_brightness", 32: "ind_brightness",
    33: "color_map", 34: "enc_anim_channel", 35: "sw_anim_channel",
    36: "sleep_timeout_index", 37: "sleep_animation", 38: "bank_animations",
    39: "detent_size", 40: "dead_zone", 41: "disable_shift_sw_midi",
}


def hexs(data):
    return " ".join("%02X" % b for b in data)


def parse_pairs(data):
    """Find the response header (02 01) and read the (id, value) pairs after it."""
    for i in range(len(data) - 4):
        if data[i] == 0x02 and data[i + 1] == 0x01:
            pairs = {}
            j = i + 4  # skip 02 01 and the two unused bytes
            while j + 1 < len(data):
                pairs[data[j]] = data[j + 1]
                j += 2
            return pairs
    return None


def main(timeout=2.0):
    in_name, out_name = find_ports()
    banner("p12c - read the global config over SysEx")
    with mido.open_input(in_name) as inp, mido.open_output(out_name) as out:
        out.send(mido.Message("sysex", data=[0x00, 0x01, 0x79, 0x02, 0x00]))
        deadline = time.monotonic() + timeout
        reply = None
        while reply is None and time.monotonic() < deadline:
            for msg in inp.iter_pending():
                if msg.type == "sysex" and 0x79 in list(msg.data)[:4]:
                    reply = list(msg.data)
            time.sleep(0.002)
    if reply is None:
        print("FAIL: no config response in %.1f s" % timeout)
        return 1
    print("raw: %s" % hexs(reply))
    pairs = parse_pairs(reply)
    if not pairs:
        print("FAIL: could not find the 02 01 response header")
        return 1
    for key in sorted(pairs):
        print("  %2d %-22s = %3d" % (key, FIELD_NAMES.get(key, "?"), pairs[key]))
    index = pairs.get(36)
    if index is None:
        print("FAIL: field 36 missing")
        return 1
    if index >= len(SLEEP_TIMEOUT_MAP):
        print("sleep timeout index %d is out of range (0..7)" % index)
        return 1
    minutes = SLEEP_TIMEOUT_MAP[index]
    if minutes == 0:
        print("sleep timeout index %d -> 0 minutes -> the panel NEVER sleeps" % index)
    else:
        print("sleep timeout index %d -> %d minutes" % (index, minutes))
    return 0


if __name__ == "__main__":
    sys.exit(main())
