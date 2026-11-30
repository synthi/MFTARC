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
test/           host tests:  lua test/run.lua
docs/           probe results, arc script survey, usage notes
tools/probe/    Python 3 probes (mido + python-rtmidi) run on the Mac with an MFT
tools/install.sh    copy the mod into a norns dust (and nothing that looks like a script)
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
lib/mod_params.lua    the settings menu (PARAMETERS > "MOD - MFT ARC")
lib/mod.lua           THE MOD: midi hooks, native mode, 4 virtual arcs, output tick
scripts/mft_arc_test.lua   16-knob hardware test script (see below)
tools/bench_hot_path.lua   host cost estimate of the output path
```

```bash
~/.local/bin/lua test/run.lua          # 885 checks
~/.local/bin/lua tools/bench_hot_path.lua
```

What the 30 surveyed arc scripts actually draw, and why one mapping rule covers them:
`docs/arc-usage-survey.md`. How the output is shaped (smoothing times, kernel, comet in
degrees, dither, keepalive) and what it costs: `docs/render-tuning.md`.

## Machine model

One MIDI Fighter Twister = up to four virtual **arc-4** devices, one per row of four knobs:
knob (row *d*, column *r*) is ring *r* of arc *d*. `a:segment(2, ...)` is the second knob of
that row. Arc device ids are 201..204, far from the small ids matron gives real arcs, and a
real arc keeps its vport if one is plugged in.

**Which row is which arc** is a setting, not a constant: `primary_row` (1..4) is the physical
row arc 1 draws on and `row_dir` (`up`/`down`) is where the next arc goes, wrapping at the
edge. The default is **arc 1 on the bottom row, going up**: rows read bottom to top as arcs
1..4, so the arc you reach for first is the closest one and there is no jump in the middle.
`primary_row = 1, row_dir = "down"` is the old top-down layout.

## Settings: PARAMETERS > MOD - MFT ARC

Everything the mod does is in one parameter group (added by `lib/mod_params.lua`), so it is
reachable with the encoders, mappable, and saved like any other norns setting:

```
arc 1 on row      1..4  which physical row arc 1 draws on        (default 4 = bottom)
next arc goes     up/down                                    (default up)
led colour        single / per arc / per knob                (default single)
colour            white warm amber orange red pink magenta purple violet blue cyan ice green lime yellow
knob step         1..64  arc ticks per detent                    (default 8)
acceleration      off/on                                   (default on)
arc key from      first knob / any knob                     (default first knob)
brightness        2..127  ceiling for the moving levels        (default 127)
led floor         0..127  what "off" looks like                    (default 0)
blank delay       0..5000 ms before a cleanup blank             (default 250)
keepalive off     0..60 min of inactivity, 0 = never            (default 0)
output mode       frames (patched firmware) / position (stock)
led kernel        linear / cosine
comet tail        0..90 deg                                       (default 0)
blur              0..45 deg                                       (default 0)
attack            0..500 ms                                      (default 15)
release           0..1000 ms                                     (default 90)
dither            off/on                                        (default off)
+ print status    the status line, in maiden
+ save settings   write dust/data/mft_arc/mft_arc.conf now
+ reload settings read the file back, discarding unsaved menu edits
```

A change applies immediately (the panel repaints and the config SysEx is resent) and is
written to `dust/data/mft_arc/mft_arc.conf` once the menu has been quiet for 1.5 s — one file
write per encoder tick would be unkind to an SD card.

Two norns facts shape the code: `script.clear()` calls `params:clear()`
(`lua/core/script.lua:108`), so the group is re-added from `hook.script_post_init` after every
script change, and reading a parameter that is not there *raises*
(`lua/core/paramset.lua:491`) — the "invalid paramset index" spam some mods print at boot —
so nothing touches `params:get` without checking `params.lookup` first.

**Colours.** `single` paints all sixteen rings one colour (the default, white). `per arc`
gives each virtual arc one of the four base colours, so a row is one colour. `per knob` is the
old behaviour: one colour per column. The four base colours are `rings[1..4].rgb` in the
config file if you ever want to edit them by hand.

## On the norns

```bash
./tools/install.sh                    # -> $HOME/dust, or the desktop's Grey Area folder
./tools/install.sh /media/norns/dust  # or say where
```

```
dust/code/mft_arc/          <- lib/, test/, docs/, README (no scripts/, no tools/)
dust/code/mft_arc_test/mft_arc_test.lua    <- copy of scripts/mft_arc_test.lua
```

`scripts/` and `tools/` are deliberately **not** copied: `SYSTEM > SELECT` lists every `*.lua`
under `dust/code` except paths matching `/(lib|data|crow|test|docs)/`
(`lua/core/menu/select.lua:62`), so they used to appear as two extra "scripts" that do
nothing. The installer also removes them from an older copy. `test/` and `docs/` stay because
they are filtered out of that list and `lua test/run.lua` then works on the device too.

Mods are loaded once at startup (`lua/core/startup.lua:125`), so a fresh copy needs a
restart (`SYSTEM > RESTART`), then `SYSTEM > MODS` shows `mft_arc` and it loads with its
name in `dust/data/system.mods` (that file is a Lua table — edit it as
`"mft_arc",` or just flip it in `SYSTEM > MODS`).

Nothing else is needed to switch it on. norns never calls a mod's `init()`
(`lua/core/mods.lua:60` only does `require`), so the module starts itself when it is loaded,
registers its four virtual arcs with `_norns.arc.add` and — because norns only links a device
to a vport when the vport carries the same name — names the free vports after them, so
`arc.connect(1..4)` works without touching `DEVICES > ARC`. A real arc assigned there keeps
its vport. In maiden you should see:

```
loading mod: mft_arc (mft_arc/lib/mod)
mft_arc: 4 virtual arcs, 4 wired to vports
mft_arc: arc 1 on row 4, settings in PARAMETERS > MOD - MFT ARC
```

and `MFT_ARC 1..4` in `SYSTEM > DEVICES > ARC`. A script change tears the Lua side down
(`script.lua` kills the clock, `midi.cleanup()` nils every `dev.event`, `params:clear()`
empties the parameter set), so the mod re-arms from `hook.script_post_init` and stays wired —
settings included — across script changes.

Enable it in SYSTEM > MODS, then run `mft_arc_test`, which is a picture you can read rather
than a diagnostic:

* each knob shows one dim **marker** (which knob it is) and one **bar** (its value, 64 turns =
  a full circle). The marker stays put; only the bar moves, and only on the knob you turned;
* pressing a knob lights up every marker in that row: that is the arc key;
* the second screen line is the row map in use, e.g. `a1..a4 rows 4 3 2 1 up`;
* ENC 1 prints the CPU cost of the output stage, ENC 2 measures the live heap over 10 s of
  drawing (both also go to maiden).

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
