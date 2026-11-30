# mft-arc — monome arc emulation on a Midi Fighter Twister (MFT) for norns

Private project, personal use. Read this whole file before doing anything.
Work ONLY on the phase the user tells you. Do not start the next phase on your own.
`BRIEF_FIRMWARE.md` supersedes section 0 and section 7 where they conflict.

## 0. Goal and hard constraints

- A **norns mod** that makes a Midi Fighter Twister appear to norns scripts as monome **arc** device(s):
  `arc.connect()` works, `a.delta(n,d)` fires from knob turns, `a:led/all/segment/refresh` draw on the knob rings.
- Firmware: original constraint was "stock official firmware 2026-11-20, never require a custom firmware".
  **Superseded by BRIEF_FIRMWARE.md**: a private custom build is approved.
- Use the MFT **Native Mode** (host takes over the display, banks stay intact). Nothing is auto-detected:
  protocol constants live in one file (`lib/mft_proto.lua`) and are hardcoded for the firmware below.
- No contact with the vendor, nothing published. Private GitHub repo.
- Lua 5.3 (norns). No external dependencies in the norns mod.

## 1. Workflow rules (you are the implementer, the architect reviews)

1. One phase at a time. At the end of a phase: commit, then send the user a report (template in section 8). Stop and wait.
2. Small files, small functions. Pure logic goes in `lib/` modules with no norns dependencies so it can be
   unit-tested on the host with `lua5.3`.
3. If a fact is not in this file and you need it, **read the source** (links in section 9) and quote the
   relevant lines in your report. Do not guess protocol details. If unsure, write the question in the report
   instead of inventing behavior.
4. No allocations in hot paths (reuse tables). Wrap MIDI sends in `pcall`. Prefix logs with `[mft_arc]`.
5. Every phase has acceptance criteria. Do not mark a phase done unless each one is shown to pass
   (test output or user-run result).

## 2. Verified facts about the MFT native mode (protocol "v2")

Source of truth: repo `DJ-TechTools/Midi_Fighter_Twister_Open_Source`, branch `setup-mode`:
`doc/NativeMode.md`, `src/native_mode.c`, `src/display_driver.c`. (`master` is OLDER: different protocol.)

**Enter / leave native mode** (SysEx). Header `H = F0 00 01 79 06`.
- enter: `H 00 01 F7`   leave: `H 00 00 F7`
- Native mode is also toggled on the device by pressing the two bottom side buttons together.
  Do not bind those two buttons (side indexes 2 and 5).
- Entering native mode **resets** all native settings to defaults (dot indicator, no detent, RGB black, raw input).
- Native settings are lost when USB disconnects. If the host crashes, the MFT stays in native mode until
  replugged, so ALWAYS send "leave" on exit/shutdown/mod disable.

**Config SysEx** (only accepted while native mode is active): `H 01 <block> <block> ... F7`, blocks can be
concatenated; an invalid block aborts the rest of the message. All bytes 0..127. `ii` = knob index 0..15,
row by row (0..3 = top row).
- indicator block (5 bytes): `00 ii tt dd cc` — `tt` 0 dot, 1 bar, 2 blended bar, 3 spread; `dd` detent 0/1;
  `cc` detent colour 0..127 (0 red .. 127 blue).
- switch RGB block (5 bytes): `01 ii rr gg bb` — each 0..127.
- input mode block (5 bytes): `02 ii mm 00 ss` — `mm` 0 raw, 1 velocity-sensitive; the 4th byte is reserved
  and must be 0; `ss` max step 0..17 (0 = firmware default 17).
- SysEx buffer is 127 bytes: keep a message <= 20 blocks (100 bytes).

**Input (MFT -> host)**: all on the **system channel** (default 4 => status byte `0xB3`). The mod keeps
`SYSTEM_CHANNEL` as a constant in `lib/mft_proto.lua`.
- CC `64+i` (i = 0..15): knob twist. `delta = value - 64`. Raw mode: |delta| = detent ticks accumulated since
  the last firmware scan (usually 1, can be more on fast turns). Velocity mode: |delta| up to `ss`.
- CC `80+i`: knob press, 127 = down, 0 = up.
- CC `96+j` (j = 0..5): side buttons, 0..2 left column top->bottom, 3..5 right column. 127/0.
- Hardware: about 96 ticks per knob revolution; the firmware polls the encoders every ~1.2 ms.

**Output (host -> MFT)**: CC `64+i` on the system channel, value 0..127 = ring position. CC numbers outside
64..79 are ignored by native mode.
- The firmware re-renders every ring continuously from the last stored position and config, so you only send
  on change.
- Throughput: the firmware redraws up to 6 rings per main-loop pass; the vendor's own comment measures
  2-8 ms LED latency with feedback at 1 message/ms. **Budget: never exceed ~300 messages/s from the mod**
  (configurable).

**Ring rendering (what a position means)** — 11 white LEDs, index 0..10, LED 5 is at 12 o'clock:
- Geometry, measured in p15: `angle_k = -135 + 27*k` degrees clockwise from 12 o'clock, so
  LED 0 = 7:30, LED 2 = 8:42, LED 5 = 12:00, LED 8 = 3:18, LED 10 = 4:30. A 270° arc with 27° per
  step and 90° empty at the bottom. Two independent confirmations: the stock firmware centres its
  bit mask on `0x0400` (bit 10 of bits 5..15, i.e. five LEDs each side of 12 o'clock), and the
  vendor describes the sweep as "the standard 270º arc of a standard fixed pot". Consequence: the
  LEDs nearest to 3 and 9 o'clock sit about 9° inside, they are not at 90°. Keep this as a config
  table (`led_angles`), never as a formula hidden in the renderer.
- dot (0): one LED, `floor(pos/11.65)`; quantised to 11 positions. `pos = 0` => ring OFF (for non-detent types).
- bar (1): LEDs 0..k lit.
- blended bar (2): like bar, the leading LED has fractional PWM brightness => smooth. `pos = 0` => OFF.
- spread (3): symmetric from LED 5 outward, half-width about `(pos-1)*5/126`; `pos <= 0` => OFF.
- detent = 1: "centred" mode, bars start from the middle; at pos 63/64 only the red/blue detent LED shows.
- **Ring brightness is fixed at maximum in native mode. There are no animations. There is no per-LED control.**
  Do not try to work around this with undocumented messages. (Superseded by the firmware track, which adds a
  per-LED frame block — see BRIEF_FIRMWARE.md.)
- RGB under the knob: 7 bits per channel, firmware white-balances it.

## 3. Verified facts about norns (arc and MIDI)

Read these files in the cloned `monome/norns` repo (`lua/core/`): `arc.lua`, `vport.lua`, `midi.lua`, `mods.lua`.
- `_norns.arc.add(id, serial, name, dev)` is a plain Lua function: it creates `Arc.new(...)`, stores
  `Arc.devices[id]`, assigns the first free of 4 arc vports **by device name** (`name.." "..serial`, so names
  must be unique), and calls `Arc.add(dev)`.
- `Arc.vports[n].led/all/refresh/segment/intensity` are wrappers that call `self.device[method](self.device, ...)`
  **dynamically**. So the mod creates the device with `_norns.arc.add(id, serial, name, nil)` and then
  **overrides `led`, `all`, `refresh`, `segment`, `intensity` on that device table**; the C functions
  (`_norns.arc_set_led` ...) must never be reached with `dev = nil`.
- Events into scripts: `_norns.arc.delta(id, ring, delta)` and `_norns.arc.key(id, ring, z)`.
- Removing: `_norns.arc.remove(id)`.
- Script semantics: `ring` 1..4, `x` 1..64, `val` 0..15. Core `Arc:segment(ring, from, to, level)` is
  implemented in Lua by calling `led` 64 times; the mod overrides it with a direct implementation.
- MIDI: `_norns.midi.add(id, name, dev)` -> `Midi.add(d)`. Hook it (wrap the original, call it). Match the
  device by name containing `Midi Fighter Twister`. Incoming data: set `d.event = function(data) ... end`
  (data = table of bytes). Sending: `d:send(table_of_bytes)`; for SysEx include `0xF0 ... 0xF7` — verify in
  `midi.lua` (`Midi:send`) and in matron's `_midi_send` that a raw byte table is passed through untouched,
  and report.
- Mods: file `lib/mod.lua` inside the mod folder under `dust/code/`; use `core/mods` hooks
  (`system_post_startup`, `system_pre_shutdown`, `script_pre_init`, `script_post_cleanup`).
  `Arc.cleanup()` runs on script change and calls `all(0)`, `refresh()` on every arc device, so those methods
  must be safe to call at any time.
- Closest existing example of a virtual grid/arc device mod: `becks/web-monome`. Read its mod to copy the
  registration pattern.

## 4. What the emulation will and will not do (be honest in code and docs)

- Input: full (delta, press). 4 virtual arcs = 4 knob rows. Knob press = `arc.key`.
- Output: with stock firmware, approximate: 64 LEDs x 16 levels cannot fit 11 LEDs at fixed brightness; the
  mod reduces each ring to a position + style. With the patched firmware, per-LED levels are available and
  `lib/ring_render.lua` maps 64 arc levels onto the 11 ring LEDs. Intensity goes to the knob RGB colour.

## 5. Architecture

```
mft_arc/                      (repo root = dust/code/mft_arc)
  lib/mod.lua                 norns glue only: hooks, device registration, timers
  lib/mft_proto.lua           PURE: constants, sysex builders, input decoders
  lib/ring_render.lua         PURE: 64x16 LED frame -> 11 per-LED levels + wedge (main path)
  lib/ring_reduce.lua         PURE: 64x16 LED frame -> {pos, style} (stock-firmware fallback)
  lib/arc_map.lua             PURE: knob/row <-> arc/ring mapping, delta scaling
  lib/out_queue.lua           PURE: dirty tracking + rate-limited message queue
  lib/config.lua              defaults + load/save (norns data path)
  lib/profiles.lua            PURE: per-script mapping profiles
  test/run.lua                host test runner (lua5.3), test/*_spec.lua
  tools/probe/*.py            hardware probes (Python 3, mido + python-rtmidi, Mac)
  docs/probe-results.md       probe results
  docs/arc-usage-survey.md    survey of arc drawing styles in real scripts
  docs/arc-profiles.md        script -> mapping profile table
```

Data flow: knob turn -> CC (sys channel, 64+i) -> `mft_proto.decode` -> `arc_map` (scale) -> `_norns.arc.delta`.
Script draws -> `led/segment` write into a frame buffer per virtual ring -> `refresh()` marks dirty ->
`out_queue` flushes at <= budget msgs/s -> `ring_render` -> per-LED SysEx block (patched fw) or
`ring_reduce` -> position CC (stock fw).

## 6. Phases

### Phase 0 — Viability probes (GATE, no norns needed)
Python scripts in `tools/probe/` that the user runs on a Mac with the MFT connected. Each prints a clear
PASS/FAIL line plus numbers. Ask the user for any observation that needs eyes.
- `p01_ports.py`: list MIDI ports, find the MFT in/out.
- `p02_native.py`: send "enter native", print every incoming message for 20 s while the user turns/presses
  knobs and side buttons. Reports: observed status byte (=> system channel), CC ranges, delta values.
- `p03_ring_sweep.py`: knob 0, each type 0..3, sweep 0..127 step 1 every 40 ms. User confirms visually.
- `p04_live_turn.py`: while the user turns knob 0, send position updates at 100 Hz. No freeze window?
- `p05_throughput.py`: 4 rings at 30, 60, 120, 250 msg/s; user reports flicker/lag; script reports jitter.
- `p06_delta_stats.py`: histogram of |delta| slow/fast, raw and velocity (`ss` = 3 and 17).
- `p07_batch.py`: one SysEx with 16 indicator blocks, one with 16 RGB blocks.
- `p08_leave.py`: leave native mode; user confirms normal banks work.
- `p09_multiplex.py` (OPTIONAL): one ring, K dots (2,3,4) by cycling the position at R Hz (60..300).
Deliverable: `docs/probe-results.md`. **GATE**: GO/NO-GO from the architect; do not start Phase 1 before GO.

### Phase 1 — Pure libraries + host tests
`mft_proto`, `ring_reduce`, `arc_map`, `out_queue`, `config` + tests runnable with `lua5.3 test/run.lua`.
- `mft_proto`: builders for enter/leave/indicator/RGB/input-mode/ring-frame blocks (batching, <=20 blocks per
  message), `encode_position(i, pos)`, `decode(status, d1, d2)` -> `{kind="twist"|"press"|"side", index, value}`.
  Tests compare against the exact byte strings in section 2.
- `arc_map`: row r (0..3) -> virtual arc r+1, knob column c (0..3) -> ring c+1; `scale_delta(d, k)` with a
  configurable factor (default 8) and optional acceleration, integer output, never 0 for non-zero input unless
  configured.
- `ring_reduce(levels[1..64])`: `{pos 0..127, style, peak}`; rules: all zero -> pos 0; lit run starting at the
  ring origin and contiguous -> blended bar, `pos = round(length/64*127)`; otherwise dot at the
  level-weighted circular centroid with configurable `offset`/`span` (defaults 0 and 64 LEDs). `peak` = max.
- `out_queue`: last sent value per ring; enqueue only changes; flush <= `budget` messages per tick; drop
  superseded values; SysEx config messages have priority.
Acceptance: all tests pass; coverage includes clamping, wrap-around centroid, empty frame, full frame.

### Phase 2 — norns mod skeleton: input only
`lib/mod.lua`: hook `Midi.add` to find the MFT, enter native mode, send config, register 4 virtual arcs via
`_norns.arc.add` with unique names ("mft arc 1".."mft arc 4"), override their methods with no-op safe stubs,
decode incoming CCs and call `_norns.arc.delta` / `_norns.arc.key`. Leave native mode and remove arcs on device
removal, `system_pre_shutdown`, and mod disable.
Acceptance (user runs on norns): a minimal test script prints `delta` and `key` for each of the 16 knobs; arcs
show up in SYSTEM > DEVICES > ARC; unplug/replug works; leaving the script menu leaves the MFT ok; shutdown
restores normal MFT banks.

### Phase 3 — Output
Implement `led/all/segment/intensity/refresh` on the virtual devices: write into per-ring 64-entry frame
buffers; `refresh()` marks dirty; a metro (default 100 Hz) runs `out_queue` and sends output (patched
firmware: per-LED ring frames; stock: position CCs) plus RGB (colour per ring identity, brightness from `peak`).
`segment()` implemented directly, not via 64 `led()` calls.
Acceptance: a test script drawing a moving dot, a fill bar and a "position + width" segment on all 4 rings
behaves as described in section 4; no message flood (measure messages/s and report).

### Phase 4 — Mod menu and persistence
mod.menu page (norns mod menu API): enable/disable, delta scale, acceleration on/off, velocity mode + max
step, ring `offset`/`span`, per-ring RGB colours, message budget. Save/load in the norns data folder.

### Phase 5 — Real scripts
Test with real arc scripts the user names; fix issues; write `docs/USAGE.md` (short).

### Phase 6 — Optional experiments (only if the user asks)
Multi-dot via time multiplexing (depends on `p09`); alternative "classic mode" on a dedicated bank.

## 7. Things NOT to do

- No custom firmware, no firmware patches, no DJTT contact. (**Replaced by BRIEF_FIRMWARE.md**: a private,
  never-published custom build is approved. No DJTT contact still holds.)
- No auto-detection of firmware version or protocol.
- No CC numbers outside 64..101 on the system channel while native mode is active.
- No SysEx batches > 20 blocks. No sending positions faster than the budget.
- No writing outside this repo except the user's norns `dust` folder when told to deploy.

## 8. Report template (max 30 lines)

```
PHASE n — status: done | blocked
Files changed: ...
How to verify: <commands>
Results: <test output summary, numbers>
Deviations from the brief: ...
Open questions: ...
```

## 9. References (clone/read as needed; return short extracts to the architect)

- MFT firmware source: `https://github.com/DJ-TechTools/Midi_Fighter_Twister_Open_Source` (branch `setup-mode`)
- norns: `https://github.com/monome/norns` (`lua/core/arc.lua`, `vport.lua`, `midi.lua`, `mods.lua`; matron
  `_midi_send` / `dev_midi`)
- virtual arc/grid mod example: `https://github.com/becks/web-monome`
- midigrid mod (device registration pattern): search GitHub for `midigrid` norns mod
- arc docs: `https://monome.org/docs/norns/reference/arc`

## 10. Research tasks the architect may ask you to run (return only summaries/extracts, <60 lines each)

- R1: List forks of `DJ-TechTools/Midi_Fighter_Twister_Open_Source`, and for each fork grep `native_mode.c`,
  `sysex.c`, `midi.c` for anything that sets a ring pattern or per-LED brightness. Report fork, file, line,
  one-line description.
- R2: In `becks/web-monome`, show the lines that register the virtual arc and override methods.
- R3: In norns `matron`, confirm how a Lua byte table is sent by `_midi_send` (SysEx framing) and any max length.



