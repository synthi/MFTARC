# mft-arc

A norns **mod** that makes a Midi Fighter Twister (MFT) look like one to four
monome **arc** devices: `arc.connect()` succeeds, knob turns fire
`a.delta(n, d)`, and `a:led/all/segment/refresh` draw on the 11-LED rings.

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

The firmware itself lives in a separate clone,
`synthi/Midi_Fighter_Twister_Open_Source` (a fork of
`DJ-TechTools/Midi_Fighter_Twister_Open_Source`): branch `mft-arc-fw` at `aa83296`, three
commits on top of upstream `447e4e0`, which is what gives the rings per-LED frames. The patch
is generated in that clone (`fw/ring-frame.patch`) and the built hex is
`build/dist/mft-447e4e0-ring-frame-keepalive.hex`; neither is in this repo.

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
~/.local/bin/lua test/run.lua          # 3491 checks
~/.local/bin/lua tools/bench_hot_path.lua
```

What the 30 surveyed arc scripts actually draw, and why one mapping rule covers them:
`docs/arc-usage-survey.md`. How the output is shaped (smoothing times, kernel, comet in
degrees, dither, keepalive) and what it costs: `docs/render-tuning.md`. Why a Behringer
X-Touch Mini cannot stand in the panel's place: `docs/xtouch-mini-findings.md`.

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
arc 1 colour      palette + off                                   (default white)
arc 2 colour      ...                                             (default white)
arc 3 colour      ...                                             (default white)
arc 4 colour      ...                                             (default white)
arc 1 led brightness  0..127, knob RGB of row 1                  (default 127)
arc 2 led brightness  ...                                        (default 127)
arc 3 led brightness  ...                                        (default 127)
arc 4 led brightness  ...                                        (default 127)
knob step         1..64  arc ticks per detent                    (default 8)
acceleration      off/on                                   (default on)
arc key from      first/second/third/fourth knob, all knobs, sides  (default first knob)
led curve         linear gamma exp "exp soft" "exp hard" antilog "anti gamma"
                  sigmoid contrast "contrast soft" "contrast hard" log  (default gamma)
brightness        2..127  ceiling for the ring levels            (default 127)
led floor         0..127  bottom of the level window              (default 0)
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

### Quick manual, setting by setting

The list above is the index; this is what each one actually does. Every change applies the
moment you turn the encoder, is written to the config file 1.5 s later, and needs no restart,
no script reload and no re-plug. The bracketed key is the name in
`dust/data/mft_arc/mft_arc.conf`.

#### Rows and keys

**`arc 1 on row`** — 1..4, default **4** (bottom) [`primary_row`].
Which physical row virtual arc 1 draws on, counting rows 1..4 from the top. Scripts never see
this: they keep talking to arcs 1..4 and only the row underneath changes. The default puts
arc 1 in the row closest to you, with 2..4 going up.

**`next arc goes`** — `up` / `down`, default **up** [`row_dir`].
Where arc 2 sits relative to arc 1, and so on for 3 and 4, wrapping at the edge: `up` = the
row above. `arc 1 on row` = 1 with `down` is the old top-down layout (arc 1 at the top).

**`arc key from`** — `first knob` / `second knob` / `third knob` / `fourth knob` /
`all knobs` / `sides`, default **first knob** [`key_from`].
Which physical button sends `key(n, z)` to the arc of that row. `first knob` = only the knob
press in column 1 of that row, `second knob` = column 2, and so on; `all knobs` = any knob of
the row; `sides` = any of the six side buttons. `z` is 1 on press and 0 on release, and `n` is
always 1 because an arc 2025 reports a single button. `sides` always sends **arc 1**, because
the side buttons are not tied to a row — that is the way to drive a script that only does
`arc.connect(1)` without touching a knob.

#### The knob LED (the RGB under each knob)

The 11 LEDs of the ring are white and cannot change colour. The colour on the panel comes
from the RGB LED under each knob, one per ring, and it is set per row.

**`arc N colour`** — 15 palette names or `off`, default **white** [`arc_color_N`].
`white warm amber orange red pink magenta purple violet blue cyan ice green lime yellow`, or
`off` for no knob light at all on that row (the rings keep drawing). A row is one colour
across its four knobs, and nothing else on the panel is coloured.

**`arc N led brightness`** — 0..127, default **127** [`arc_level_N`].
Scales that row's colour only: `0` is the same as `off`, `40` is a dim version of the colour.
The ring LEDs have their own brightness (`brightness`, `led floor`) and this never touches
them. Colour and brightness are separate settings, so a row can be dim red while the next is
bright cyan.

#### Knob response (input, not drawing)

**`knob step`** — 1..64, default **8** [`scale`].
Arc ticks sent per physical detent. An arc reports 1024 ticks per turn and the Twister one
step per detent, so 8 ticks per detent makes a full physical turn roughly a full arc turn.
Lower it for finer control (a script's value moves less per click), raise it to cross the
ring in fewer turns. Only the input changes; nothing is drawn differently.

**`acceleration`** — `off` / `on`, default **on** [`accel`].
When on, a fast turn is multiplied (`accel_gain = 0.5` in the file: a raw delta of 2 becomes
1.5x, 3 becomes 2x, and so on), so slow turns stay fine while the whole ring stays reachable
in one gesture. Turn it off for scripts that feel jumpy, or when every detent must mean
exactly `knob step` ticks.

#### Ring brightness (how much light)

**`led curve`** — 12 names, default **gamma** [`curve`].
Maps arc level to LED level. The default inverts the eye curve so the visible steps look even;
the others trade contrast for brightness. Measured levels are in the table a few lines down.
Changing it changes the character of the whole panel: `exp hard` is the darkest, `antilog` and
`anti gamma` light almost everything.

**`brightness`** — 2..127, default **127** [`ceiling`].
Ceiling of the ring levels: the brightest an LED may get, and the top of the window the curve
works in. Lower it to dim the panel without changing its shape — it is a rescale, not a
clamp, `level = floor + (ceiling - floor) * curve(v)`.

**`led floor`** — 0..127, default **0** [`floor`].
Bottom of that same window: a cell that is *almost* zero still gets at least this level. `0`
keeps the unlit part of the ring truly black; `2..8` leaves a faint glow, which helps find the
ring in the dark. A cell whose value is exactly 0 stays off whatever the floor is.

#### Ring shape (how a value becomes a picture)

**`led kernel`** — `linear` / `cosine`, default **linear** [`kernel`].
How the light of one 64-cell arc cell is split between the two nearest LEDs. `cosine` puts
less into the far LED (14.6% instead of 25% a quarter of the way across), so edges look sharper
and isolated dots tighter. Both conserve total light.

**`comet tail`** — 0..90 deg, default **0** [`tail_deg`].
One-sided trail behind a moving peak, in degrees of arc: 80 deg is about three LEDs and past
that the trail is under 5%. It makes fast movement something you can follow; it also smears
scripts that light half the ring at once, which is why the default is off.

**`blur`** — 0..45 deg, default **0** [`blur_deg`].
Symmetric gaussian widening, sigma in degrees, normalised so a uniform ring stays uniform.
Good for scripts that draw isolated dots, bad for sharp bars and edges.

**`dither`** — `off` / `on`, default **off** [`dither`].
Temporal error diffusion: the fractional part of a level is kept and alternated between the
two hardware levels around it, so a wanted 1.5 comes out as 0,2,2,2,0,2... and the eye
averages it into a brightness the hardware cannot address directly. Needs >= 60 Hz, shows up
on gradients only, and costs the identical-frame shortcut (the frame has to keep alternating)
— leave it off unless you are chasing the last visible step.

#### Smoothing (milliseconds, not frames)

**`attack`** — 0..500 ms, default **15** [`tau_attack`].
Time constant for a level going up. `0` = no smoothing at all.

**`release`** — 0..1000 ms, default **90** [`tau_release`].
Time constant for a level coming down. Attack faster than release means no lag on a peak that
is moving, while released values fade instead of vanishing. Both are `a = 1 - exp(-dt/tau)`,
with `dt` measured from the previous output tick (clamped to 4..200 ms), so 30 fps and 60 fps
smooth identically. Smoothing happens on the linear light, before the curve.

#### Timing and lifecycle

**`blank delay`** — 0..5000 ms, default **250** [`blank_delay`].
`Arc.cleanup()` sends `all(0)` on every script change. Holding the empty frame back this long
lets the next script's `init()` cancel it, so the panel does not flash black between scripts.
`0` = obey the blank immediately.

**`keepalive off`** — 0..60 min, default **0 (never)** [`idle_minutes`].
The firmware sleeps its panel after `Sleep` minutes without MIDI, so the mod resends the frame
already on screen every 5 s. This stops that after N minutes with no input and no change, so
the panel may sleep; any knob or button wakes it and repaints. `m.status()` then reports
`keepalive idle-off`.

**`output mode`** — `frames` / `position`, default **frames** [`out_mode`].
`frames` = one level per LED, which is what everything in this manual controls, and it needs
the patched firmware. `position` = stock firmware: one position and one of five fixed styles
per ring, so the ring still follows the value but per-LED levels do not exist and curves,
tails, blur and dither have nothing to act on. If the rings show only a dot or a plain bar,
the patch is missing and the mod has already fallen back to this.

#### Actions

**`+ print status`** — the one-line summary in maiden (`m.status()`): device, native mode,
arcs wired/registered, where arc 1 is, events, messages, rings pending, keepalive state, and
`cfg=loaded|defaults <path>` so the settings file can be checked without leaving the REPL.
**`+ save settings`** — write `dust/data/mft_arc/mft_arc.conf` now.
**`+ reload settings`** — read that file back, discarding whatever the menu holds unsaved.

The file is written on its own 1.5 s after the last encoder turn, and once more on
`SYSTEM > SLEEP` (`hook.system_pre_shutdown`), so what you set is what loads next time. The
directory `dust/data/mft_arc/` is created by the mod when it is missing: a mod installed from
maiden arrives as `dust/code/mft_arc` only, and a write that cannot happen is now reported in
maiden (`settings NOT saved: <io error>`) instead of being lost in silence.

#### Settings that live only in the file

A few things are deliberately not in the menu, because they are set once and forgotten:

| key | default | what it does |
|---|---|---|
| `accel_gain` | `0.5` | how hard fast turns are multiplied, see `acceleration` |
| `velocity` | `false` | use the firmware's own velocity mode instead of scaling detents |
| `key_n` | `"one"` | key index sent by `key`: `one` (as an arc 2025 reports) or `ring` |
| `budget` | `20` | messages per flush |
| `rate_hz` | `100` | flushes per second |
| `arc_id_base` | `200` | virtual arc device ids 201..204 |
| `match_name` | `{"twister"}` | lower-case substrings that identify the MFT in `Midi.add` |
| `rings[n].map` | `"compress"` | how 64 cells are laid over 270 deg: `compress`, `crop`, `fit` |
| `rings[n].seam` | `"south"` | where the ring's gap sits: `south`, `north`, or degrees |
| `rings[n].gain`/`offset`/`span`/`gamma`/`fit` | 1 / 0 / 64 / 2 / -180..180 | per-ring trim of the same mapping |

`ema`, `marker_level` and `moving_level` are early-phase keys: still accepted so that an old
config file loads, no effect on the drawing.

#### The curves, measured

`gamma` is the default and the one tuned to the panel: the top 30 of 128 levels only buy 11%
of perceived brightness, so the curve has to be the inverse of the eye. Going back to `gamma`
restores exactly what you had. LED level (0..127) that each curve produces at arc value
0.25 / 0.50 / 0.75:

```
gamma            6 / 28 / 67      the default
exp hard         4 / 15 / 45      darker than gamma everywhere  (most contrast)
exp             12 / 32 / 67      a touch brighter than gamma in the middle
exp soft        19 / 45 / 80      clearly brighter than gamma
linear          32 / 64 / 95      flat: the top end looks compressed
antilog         60 / 95 / 115     almost everything lit, low end very bright
anti gamma      60 / 99 / 121     same idea, even flatter at the top
sigmoid         20 / 64 / 107     S: dark below half, steep through the middle
contrast        14 / 64 / 113     S with the extremes pushed further out
contrast soft   24 / 64 / 103     a gentler S than contrast
contrast hard    8 / 64 / 119     the most extreme S
log             48 / 81 / 106     bright, mild
```

See `docs/led-levels.md` for the PWM numbers behind all of this.

> History of a bug worth knowing: the curve menu used to do nothing. The option names had
> spaces (`"exp soft"`) but the config stored the canonical form (`exp_soft`), and `sanitise`
> rejected anything not canonical back to `gamma`, so the menu showed your pick, the mod kept
> drawing with the old curve. The names are now normalised in both directions
> (`led_curve.canon`, `mod_params.norm`) and covered by tests.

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

and `MFTARC 1..4` in `SYSTEM > DEVICES > ARC` (the name carries no `arc <n>` on purpose: NDLS
and others sniff it to tell an arc 2011 from a modern one). A script change tears the Lua side
down (`script.lua` kills the clock, `midi.cleanup()` nils every `dev.event`, `params:clear()`
empties the parameter set), so the mod re-arms from `hook.script_post_init` and stays wired —
settings included — across script changes. Waking up from `SYSTEM > SLEEP` is a fresh start
(`hook.system_post_startup`): the mod re-arms and **repaints all sixteen rings**, because the
panel may have kept the old picture or lost it while the display was off.

**A parameter that changes from outside the panel repaints the ring.** Many scripts (NDLS
among them) draw their arc only when they set their own dirty flag, and a parameter moved by a
MIDI controller or from the menu does not touch that flag: the value changes underneath while
the ring stays still until some knob happens to cause a redraw. norns runs the parameter action
and nothing else (`lua/core/menu/params.lua` → `params:set`, no `redraw`), so the mod watches
the parameter set — `ParamSet.set`/`set_raw`, one lookup per change — and asks the script to
repaint (`crops.dirty.arc`) when a value moves. The action still runs; the mod only observes.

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
