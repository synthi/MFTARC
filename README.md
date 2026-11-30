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
lib/mod.lua           THE MOD: midi hooks, native mode, 4 virtual arcs, output tick
scripts/mft_arc_test.lua   16-knob hardware test script (see below)
tools/bench_hot_path.lua   host cost estimate of the output path
```

```bash
~/.local/bin/lua test/run.lua          # 662 checks
~/.local/bin/lua tools/bench_hot_path.lua
```

What the 30 surveyed arc scripts actually draw, and why one mapping rule covers them:
`docs/arc-usage-survey.md`. How the output is shaped (smoothing times, kernel, comet in
degrees, dither, keepalive) and what it costs: `docs/render-tuning.md`.

## Machine model

One MIDI Fighter Twister = up to four virtual **arc-4** devices, one per row of four knobs:
knob (row *d*, column *r*) is ring *r* of arc *d*. `arc.connect(1)` gives the top row,
`a:segment(2, ...)` the second knob of that row. Arc device ids are 201..204, far from the
small ids matron gives real arcs, and a real arc keeps its vport if one is plugged in.

`primary_row` (1..4, default 1) decides which physical row arc 1 draws on; the others follow
it downwards and wrap, so `primary_row = 2` puts arc 1 on the second row and arc 4 on the
first. It is a rotation of the same four arcs, not a new mapping.

## On the norns

```
dust/code/mft_arc/          <- this repo (lib/, config, docs)
dust/code/mft_arc_test/mft_arc_test.lua    <- copy of scripts/mft_arc_test.lua
```

Mods are loaded once at startup (`lua/core/startup.lua:125`), so a fresh copy needs a
restart (`SYSTEM > RESTART`), then `SYSTEM > MODS` shows `mft_arc` and it loads with its
name in `dust/data/system.mods`.

Nothing else is needed to switch it on. norns never calls a mod's `init()`
(`lua/core/mods.lua:60` only does `require`), so the module starts itself when it is loaded,
registers its four virtual arcs with `_norns.arc.add` and — because norns only links a device
to a vport when the vport carries the same name — names the free vports after them, so
`arc.connect(1..4)` works without touching `DEVICES > ARC`. A real arc assigned there keeps
its vport. In maiden you should see:

```
loading mod: mft_arc (mft_arc/lib/mod)
mft_arc: 4 virtual arcs, 4 wired to vports
```

and `MFT_ARC 1..4` in `SYSTEM > DEVICES > ARC`. A script change tears the Lua side down
(`script.lua` kills the clock, `midi.cleanup()` nils every `dev.event`), so the mod re-arms
from `hook.script_post_init` and stays wired across script changes.

Enable it in SYSTEM > MODS, then run `mft_arc_test`. Turn any knob: a marker identifies the
knob and a bar follows it; press the leftmost knob of a row to see the arc key. ENC 1 prints
the CPU cost of the output stage, ENC 2 measures the live heap over 10 s of drawing.

The hardware checklist, with what to report on each step: `docs/TEST-PLAN.md` (step 0 is
"is the mod alive at all", with the failure modes listed).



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
