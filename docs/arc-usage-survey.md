# What arc scripts actually ask for

Survey of the 30 scripts in `arc-scripts.txt`, run on 2026-11-30. Every repo was cloned
shallow into `/tmp/mft_survey` and every `:led(`, `:segment(`, `:all(`, `:refresh(`,
`:intensity(` call was extracted with `file:line` (414 unique lines). Nothing here is
guessed: line numbers are quoted so they can be re-checked.

## 1. The contract (monome docs, authoritative)

- **OSC reference**: "arc — Note that **LED 0 is north**. LED numbers increase clockwise."
  `/ring/set n x l`, x = 0..63, l = 0..15.
- **norns Lua reference**: positions are "numbers 1 through 64, **with wrapping**", segments
  are "radians **with wrapping**", `led(ring, x, val)` takes val 0..15. Arc 2025 has **one key,
  reported as key 1**; 2012-2019 arcs have no keys at all.
- **norns study 4b**: `a:led(1,1,15)` lights "the **north-most** LED on the first ring".
  Same study: `degree = (360/1024)*position`, i.e. 1024 encoder ticks per revolution.
- **Hardware page**: "each knob is encircled by a sixty-four segment light ring, sixteen-step
  brightness per LED".

So: arc LED 1 = north = 12 o'clock, clockwise, 64 cells of 5.625 deg, full 360 deg, 16 levels.
Our Twister ring is 11 LEDs of 27 deg over 270 deg. That is the whole problem: **64 -> 11,
360 deg -> 270 deg**.

## 2. What `Arc:segment` really is (`lua/core/arc.lua`)

Not "from A to B": an interval overlap per LED, with `% tau` applied to all four arguments,
and it calls `led()` for **all 64 cells, zeros included**:

```lua
for i=1, 64 do
  local sa = tau/64*(i-1); local sb = tau/64*i
  local o = overlap_segments(from, to, sa, sb)   -- a,b,c,d all % tau
  m[i] = util.round(o / sl * level)              -- sl = tau/64
  self:led(ring, i, m[i], rel)
end
```

Three consequences scripts depend on:

| case | result | who relies on it |
|---|---|---|
| `segment(0, tau, v)` | lights **nothing** (`tau % tau = 0`) | hence `6.283`, `6.283185`, `tau-0.0001`, `tau-.1` everywhere (gemini:291, marcovaldo ring.lua:69, rangl:112, cccccccc:234) |
| `segment(a, b)` with `b < a` | **long way round** (b wrapped up into [0,tau)) | mangl:771, gemini:264/271, easygrain:72/82, rangl:97 (all inside `if/else`, see below) |
| a cell covered a fraction f | `round(f*level)` | all the anti-aliased moving dots |

Indices wrap: `led(ring, 0, v)` is LED 64, `led(ring, -1, v)` is LED 63. Used for real:
`concrete/lib/concrete_arc.lua:142` `a:led(1, -20 - arc_off, 6)`, `:158` `-28`, and
`ndls/lib/ui/components.lua:721` `(x-1)%64+1 - off`, `mlre/lib/ui_mlre.lua:285` `n - off_viz`.

Because `segment` is **absolute**, two segments on the same ring would erase each other; every
script that does two calls per ring guards them with `if/else` or `elseif` (mangl:768-772,
773-783; gemini:254-289). `lib/arc_frame.lua` reproduces all of this exactly.

## 3. Census: 30 repos, 26 really draw on an arc

- **26** call `arc.connect()` and draw with `:led`/`:segment`.
- **`stwnsh` and `tambla` never call `arc.connect()`** (0 hits). stwnsh is grid-only; tambla
  drives its arc layer through its own `sky` framework (`tambla/tambla.lua:25 sky.use('io/arc')`,
  `ArcDialGesture`/`ArcDialSmoother` at `:174-177`) and has no `:led`/`:segment` on arc.
- `concrete` and `cheat_codes_2` do connect (`concrete/concrete.lua:18`) even though their
  drawing hides behind a variable name (`concrete/lib/concrete_arc.lua`).
- **No script calls `:intensity`** and **none calls `:all(v)` with v > 0** (both greps empty).

## 4. Six drawing styles, and where they collide with our 270 deg

| style | what it draws | evidence | needs |
|---|---|---|---|
| **A** bar from north | `segment(n, 0, value, lvl)` | fugarc:614,616; cccccccc:231; gemini:252; rangl:112,116; marcovaldo ring.lua:108; arcify:131 (4 scripts) | north stays up, bar starts at the top |
| **B** whole ring, constant level | `segment(n, 0, 6.28, lvl)` | gemini:291; marcovaldo ring.lua:69 | nothing, any mapping |
| **C** window / pagination | draws only inside a fixed interval | arcify:112-113 `-pi*25/32 .. pi*26/32` (287 deg); gridofpoints:837 `190..190+degree`; silos:592 `210..210+309`; larc:421 `180..-180`, :472 `270..x-90`; eels `ring_range(42, 42+6w-1)` (53 deg) | those angles must stay where they are |
| **D** dot / marker per LED | `led(n, x, lvl)`, few LEDs | buoys:2583-2624; clarck:93-100; ribbons:197-233; seeker_ii; orca:494-524; concrete; gridofpoints:838-921; ndls; mlre | position only, no extent |
| **E** symmetric pair round north | `segment(0.5, 0.5+v)` + `segment(v-0.5, -0.5)` | mangl:769/771; gemini:262/264; easygrain:70/72,80/82; rangl:95/97 | north must be the mirror axis |
| **F** moving dot with width | `segment(pos*tau, pos*tau+0.2, 15)` | ash/angl:54; mangl:766; cccccccc:242; larc:434; rangl:89; faeng arc_guts:146 (offset by `+math.pi`) | smooth position |

Style A is by far the most common: it is the whole point of `arcify`, the library shared by
4-big-knobs, compass, cyrene and pedalboard (identical `lib/arcify.lua:112-131`).

## 5. Resolution cost of each mapping (11 LEDs)

An MFT LED spans 27 deg of the Twister ring = 24.5 deg of the usable 270 deg.

| mapping | arc degrees per MFT LED | arc cells per MFT LED | cells lost |
|---|---|---|---|
| `compress` (0.75*theta) | 32.7 | 5.8 | **0** |
| `crop` (true angles) | 24.5 | 4.4 | 25 % (south wedge) |
| `fit` over a 53 deg window | 4.8 | 0.86 | 0 (but only inside) |

Measured in `ring_render`: one full-bright cell becomes two LEDs at 117 and 10, i.e. a single
dot is clearly visible and slightly widened. Two cells closer than ~5 arc cells merge.

**One correction the real drawings forced:** the two LEDs at the ends of the 270 deg span see
only half of their angular band (the other half falls in the gap), so a uniform ring rendered
as `32 32 32 32 32 32 32 32 32 16 16` — a gradient that does not exist on an arc. It affects
style B directly (gemini ring 4, marcovaldo full-ring fills) and any low-level full ring from
arcify. `ring_render` now compensates those two LEDs (`end_gain = 2`, test: a uniform ring
gives 11 LEDs within 1 level of each other).

## 6. Conclusion: one rule covers 25 of 26

- **Default `compress`, `seam = south`, for every style.** Nothing is lost, north stays up
  (style A bars start at LED 6 = 12 o'clock), style E stays symmetric about LED 6, style F
  keeps its position, style C keeps its angles (silos' 210..519 and larc's 180..-180 both
  land inside -112..+119 after compression, so not even the gap is involved).
- **`fit` pays off only for a genuinely narrow window**: eels (53 deg) gains 7x resolution,
  gridofpoints when its `degree` param is small. It is a per-ring, per-script choice; nothing
  in the survey asks for it by default. It lives in the config file (`rings[n].map`, `.fit`),
  not in the parameter menu: the menu covers what a player changes while playing (rows,
  colour, brightness, touch), not the geometry of one ring.
- **`crop` is not needed by any of the 30** (no script draws exactly 270 deg). Keep it as a
  manual option for people who want true angles and accept losing the south wedge.
- **`seam = north` is cosmetic**: no style in this set distinguishes the loop start/end of a
  full circle, because style B is a constant level.

## 7. Prior art, and what we take from it

- **`wangpy/toga`** (`lib/togaarc.lua`, TouchOSC): **copies `Arc:segment`'s overlap math
  verbatim**, keeps a `new_buffer`/`old_buffer` 4x64 pair and only sends LEDs that changed on
  `refresh()`. It has 64 OSC LEDs, so it never faces the 11-LED problem. It also does **not**
  register a device: the script must `include "toga/lib/togaarc"`. Its `led()` has no index
  wrapping (`if x > cols or y > rows then return end`), so `led(0,...)` would index nil, and
  `intensity` is not implemented.
- **`sasha-ilatovskii/oscgard`** (`lib/arc.lua`): a mod, but a *drop-in replacement* module
  again (`include("oscgard/lib/arc")`, "scripts currently need to be patched"), serialosc-shaped
  OSC to a TouchOSC-style client, full 64 LEDs.

Both are shadow modules; neither registers a virtual device with norns. Our approach differs
deliberately: a real `_norns.arc.add()` plus method overrides, which works because
`vport.wrap_method` dispatches dynamically (`lua/core/vport.lua`:
`if self.device then self.device[method](self.device, ...) end`), so scripts need no patching.
We do reuse their two good ideas: the verbatim segment math (`lib/arc_frame.lua`, tested) and
dirty-tracked buffers (`lib/out_queue.lua`).

## 8. Phase 2: what norns actually does (source, not memory)

Answers to the questions that decide how the mod is built.

**`n` in `delta`/`key` is the ring (encoder) index, 1-based.** `matron/src/weaver.cc:2360`:

```c
void w_handle_arc_encoder_delta(int id, int n, int delta) {
    _push_norns_func("arc", "delta");
    lua_pushinteger(lvm, id + 1); // convert to 1-base
    lua_pushinteger(lvm, n + 1);  // convert to 1-base
```

`matron/src/events.cc:254` passes `e->encoder.number` through untouched, and libmonome
numbers encoders from 0, so Lua sees 1..4. The single button of an arc 2025 arrives as
`n = 1` because it sits on encoder 0. **Device ids are 1-based in Lua too** (`id + 1`), so
`Arc.devices` is keyed by small numbers and our 201..204 can never collide.

**Interception happens on the DEVICE, not the vport.** `Arc.connect(n)` returns
`Arc.vports[n]`, whose `led/all/segment/refresh` are `vport.wrap_method` closures:

```lua
-- lua/core/vport.lua
if self.device then return self.device[method](self.device, ...) end
```

so replacing `dev.led` on the table stored in `Arc.devices[id]` is what a script's
`a:segment(...)` calls. `Arc:all(val)` means "all rings of this device" (it calls
`_norns.arc_all_led` with no ring), and `_arc_set_led` converts both the ring and the LED
index from 1-based itself.

**`_norns.arc.delta(id, n, d)` dispatches twice**: `device.delta(n, d)` and
`vports[device.port].delta(n, d)`. A script that does `a.delta = f` writes the *vport*
callback, so the virtual device must have been given a vport (`device.port`), which
`Arc.update_devices()` assigns by matching `vports[i].name` with `device.name`. If all four
vports are taken by real arcs, the mod delivers to the vport-level callback itself.

**`Arc.cleanup()` runs on every script change** and does `dev:all(0)` + `dev:refresh()` for
every device. Our `refresh()` is a no-op (the output is time driven), and a frame that goes
empty is not sent immediately: `blank_delay` (0.25 s) postpones it, so the next script's
`init()` cancels the blank instead of the panel flashing black. Tested both ways.

**MIDI input is dispatched per device AND per vport** (`lua/core/midi.lua:461`):

```lua
if d.event ~= nil then d.event(data) end
if d.port then if Midi.vports[d.port].event then Midi.vports[d.port].event(data) end end
```

so claiming `dev.event` does not steal the handler a script sets with `midi.connect(n)`;
they are both called, device first. There is no global `midi.event` in mainline norns.

## 9. Registration, vports and the script lifecycle (measured on grey-area, norns 260102)

Four things that the first hardware run got wrong, all of them readable in the source:

1. **`_norns.arc.add(id, serial, name, dev)`** is the registration entry point
   (`lua/core/arc.lua:206`). It builds the device, stores it in `Arc.devices[id]`,
   refreshes the vports and calls the user callback `Arc.add(dev)`. There is no `norns.arc`
   table; `Arc.connect(n)` returns `vports[n]`, not a device.

2. **A registered device is not a usable arc.** `Arc.update_devices()` (`:184`) links a
   device to a vport only when `device.name == Arc.vports[i].name`, and a fresh vport is
   called `"none"`. Until a name matches, `device.port` is nil and `_norns.arc.delta()`
   (`:227`) sends the turn to nobody: `arc.connect(n)` hands the script a vport with no
   device behind it. On a real arc the player does that match in `SYSTEM > DEVICES > ARC`
   (`lua/core/menu/devices.lua:48`); for a virtual arc the mod does it itself, on free
   vports only, so a real arc keeps the port it was given.

3. **norns never calls a mod's `init()`.** `Mods.load` (`lua/core/mods.lua:56-63`) does
   `require(package_path)` and nothing else, so a mod that only defines functions does
   nothing at boot: no arcs in DEVICES, no claimed device, no ticks. This is invisible if
   the mod's own test script calls `init()` by hand, which is exactly how it went unnoticed.

4. **A script change unloads the mod's world.** `Script.clear` (`lua/core/script.lua`)
   calls `arc.cleanup()` (`:68`, zeroes the frames through the device methods and drops the
   vport handlers), `midi.cleanup()` (`:69`, nils `dev.event` on every device and replaces
   `midi.add/remove` with no-ops) and `clock.cleanup()` (`:77`, kills every coroutine,
   including a mod's tick). The core does offer hooks for mods (`lua/core/hook.lua`:
   `script_pre_init`, `script_post_init`, `script_post_cleanup`, `system_post_startup`,
   `system_pre_shutdown`), and `script_post_init` fires after the new script's `init()`,
   which is the only correct place to re-register, re-claim and restart the clock.

Everything above is now asserted in `test/` against a fake that reproduces it, including the
two `cleanup()` functions with their real side effects.



