# mft-arc

A norns **mod** that makes a Midi Fighter Twister (MFT) look like one to four
monome **arc** devices: `arc.connect()` succeeds, knob turns fire
`a.delta(n, d)`, and `a:led/all/segment/refresh` draw on the 11-LED rings.

Private project, personal use only. The MFT firmware source it builds on is
"view and modify for personal use" — **never publish firmware sources, patches
or hex files**, keep this repo private.

## What is in here

```
lib/            norns glue + pure Lua logic (no norns dependencies in pure parts)
test/           host tests:  lua5.3 test/run.lua
docs/           probe results, arc script survey, usage notes
tools/probe/    Python 3 probes (mido + python-rtmidi) run on the Mac with an MFT
BRIEF.md        the specification (read this first)
BRIEF_FIRMWARE.md  firmware addendum: supersedes BRIEF.md section 0 / section 7
```

The firmware itself lives in a separate clone of
`DJ-TechTools/Midi_Fighter_Twister_Open_Source` (branch `setup-mode`, commit
`447e4e0`); the ring-frame patch generated for this project is
`fw/ring-frame.patch` in that clone, not here.

## Pure modules (host tested, no norns dependencies)

```
lib/mft_proto.lua     protocol v2: constants, SysEx builders, input decoding
lib/arc_map.lua       knob index -> virtual arc / ring, delta scaling
lib/arc_frame.lua     the 64-cell ring buffer with exact norns Arc:segment/led semantics
lib/ring_render.lua   64 arc cells -> 11 per-LED levels  (patched firmware)
lib/ring_reduce.lua   64 arc cells -> position + style    (stock firmware)
lib/led_curve.lua     level <-> light, gamma, floor/ceiling  (docs/led-levels.md)
lib/out_queue.lua     dirty tracking + rate limited sending
lib/config.lua        defaults, sanitation, save/load
```

```bash
~/.local/bin/lua test/run.lua     # 298 checks
```

What the 30 surveyed arc scripts actually draw, and why one mapping rule covers them:
`docs/arc-usage-survey.md`.

## Hardware probes

```
cd tools/probe
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements.txt
python3 p01_ports.py
```

`p01`..`p09` work on stock 2026-11-20 firmware. `p10` needs the patched
firmware. Every probe leaves native mode on exit; if a probe dies half way,
replug the MFT.

## Deploying to norns

Copy (or symlink) this repo to `~/dust/code/mft_arc` on the norns and enable
`MFT ARC` in SYSTEM > MODS.
