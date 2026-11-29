# BRIEF addendum — Firmware track (supersedes BRIEF.md where they conflict)

The user approves a custom firmware for private use. The "stock firmware only" rule (BRIEF.md section 0) and
"no firmware patches" (section 7) are **replaced** by this file. Everything else in BRIEF.md still holds.

Licence: the vendor source is "view and modify for personal use only; no publishing or distribution". Keep the
repo **private**. Never push firmware sources, patches or hex files to any public place.

## 1. Why

Stock native mode only exposes ring *position + style* with fixed brightness. A fluid arc needs per-LED
brightness. The hardware already supports it: the display driver renders PWM from `display_frame_buffer`
(80 frames x 32 bytes; per encoder 2 bytes per frame; active-low bits; byte0 bits 7..5 = ring LEDs 9..11,
bits 1..0 = detent LEDs, bits 4..2 = RGB; byte1 = ring LEDs 1..8). Firmware just never exposes per-LED levels.

## 2. Already verified by the architect (do not redo, just reproduce)

- Base: `DJ-TechTools/Midi_Fighter_Twister_Open_Source`, branch `setup-mode`, commit `447e4e0` (20261001).
  MCU ATxmega128A4U: 128 KB flash, **8 KB RAM**.
- Builds on Linux with `avr-gcc 7.3.0` using `build_firmware.sh`. Baseline: text 50402, data 286, bss 7230 =>
  **RAM free ~676 B before stack. RAM is the constraint. Do not add buffers.**
- `ring-frame.patch` (3 files: `display_driver.c/.h`, `native_mode.c`) applies on `447e4e0` and builds:
  **+408 B flash, +2 B RAM**.

## 3. What the patch adds

New native-mode SysEx sub-block inside the existing config batch:
`F0 00 01 79 06 01 | 03 ii l0 l1 ... l10 | F7`   (13 bytes per ring; `ii` 0..15; `l0..l10` = LED 1..11 level
0..127; blocks can be concatenated with the others, keep message <= 100 bytes, i.e. <= 7 ring blocks)
- Writes the PWM frames of that ring directly (`set_indicator_levels()` in `display_driver.c`; pattern recomputed
  only where a level threshold is crossed, ~12 recomputes per ring).
- Sets bit `ii` in `nm_state.ring_raw_mask`; while set, `native_mode_update_encoder_display_single` skips the
  positional render for that ring (RGB still rendered).
- A positional CC (system channel, CC 64+ii) clears the raw bit (back to normal positional mode). Entering
  native mode resets the mask.
- LED order: LED 1 = ring minimum (lower left), LED 6 = 12 o'clock, LED 11 = ring maximum (lower right).
- Level maps to PWM duty `level*80/128` frames of 80 (about 80 distinguishable steps; response is linear, so
  the host applies gamma).

## 4. Phases (firmware track)

**F0 — Reproducible build + safe flash.** Clone repo, `git checkout 447e4e0`, run
`build_firmware.sh <repo>`; confirm sizes equal the baseline. Produce `mft.hex`. User flashes the UNPATCHED
self-built hex with Midi Fighter Utility (Tools > Load Custom Firmware; connect directly, no hub) and confirms
normal operation. **Recovery**: re-flash the official 20261120 firmware from the Utility at any time. Report
sizes + any build warnings that matter.

**F1 — Apply patch, test on hardware.** `git apply --ignore-whitespace ring-frame.patch`, rebuild, check RAM
delta <= 8 B. Write `tools/probe/p10_ring_frame.py` (Python, mido): enter native mode; for ring 0: (a) all LEDs
127; (b) single LED k=0..10 sequentially; (c) ramp l_k = k*12; (d) a Gaussian blob sweeping across the 11 LEDs
at 60 Hz for 10 s; (e) send a positional CC and confirm positional mode returns; (f) 4 rings at 60 Hz
simultaneously; (g) rotate a knob while frames are being sent (must stay smooth, no missed turns; print deltas
received). User reports PASS/FAIL per item + any flicker/tearing.

**F2 — Host renderer (Lua, pure, with tests).** `lib/ring_render.lua` replaces `ring_reduce.lua` as the main
path (keep `ring_reduce` as fallback). Input: 64 levels (0..15) + mapping config. Output: `ring[1..11]`
(0..127) and `wedge` (0..1).

Verified conventions: arc LED 0 is NORTH (top) and numbers increase CLOCKWISE (serialosc docs). norns
`Arc:segment(ring, from, to, level)` takes radians; radian 0 is the start of LED 1 and LED i covers
`[(i-1)*tau/64, i*tau/64)` (see `lua/core/arc.lua`). Scripts address the ring by angle: full circles with wrap,
partial sweeps ("scaled rings" with a max angle + offset, e.g. 300 deg), "paginated" chunks, single LEDs with
wrap.
Twister geometry (ASSUMED, must be measured on the unit, all configurable in `led_angles`): 11 ring LEDs over
~270 deg, LED 6 at 12 o'clock, LED 1 lower-left, LED 11 lower-right, `phi_k = -135 + 27*(k-1)` degrees
clockwise from north; gap of ~90 deg centred at south (180); the RGB LED sits at the bottom (180).

Algorithm (per ring, every output tick):
1. Cell centre of arc LED i: `theta_i = (i - 0.5) * 360/64` degrees clockwise from north, wrapped to (-180, 180].
2. Mapping strategy `f(theta) -> phi` (config per ring, default `compress`):
   - `compress`: `phi = 0.75 * theta`. North stays at the top; the arc's south (where the circle is "cut")
     lands in the Twister gap, so the seam is invisible and nothing is lost. Angles are shrunk by 25%.
   - `crop`: `phi = theta` (true angles). Cells with `|theta| > 135` (south wedge) feed the bottom RGB pixel
     (`wedge`) instead of the ring.
   - `fit`: `phi = linear map` of a configured arc interval `[ta, tb]` (degrees, from a per-script profile) onto
     `[-135, 135]`; cells outside are dropped. For scripts that only use part of the circle.
3. Convert to linear light BEFORE splatting: `L_i = (v_i/15)^gamma` (default gamma 2.0). The PWM duty is linear
   in luminance, so no gamma is applied after the sum.
4. Splat: for each cell with `L_i > 0` and mapped angle `phi`, find the two neighbouring ring LEDs by angle and
   add `L_i*(1-w)` and `L_i*w` (w from angular distance). Energy-conserving, so a dot gliding between two LEDs
   keeps constant total light (anti-aliasing). Cells landing in the gap with no bottom pixel: split between LED
   1 and LED 11 by proximity (config `gap_policy` = split | drop).
5. `ring_k = round(127 * min(1, gain * acc_k))`, `gain` default 1.0.
6. Optional per-LED EMA smoothing `s = s + a*(t - s)` (default a = 0.6 per tick).
Tests: dot at 64 positions gives monotonic centre of mass and (before clamp) near-constant total light; empty
frame -> zeros; full frame -> all 127; compress: LED 0 and LED 63 land at opposite ends only if they are
south-adjacent, north dot lands on LED 6; crop: a south-wedge dot only changes `wedge`.

Bottom RGB LED: `wedge` (crop mode) or a constant (compress mode) scales the ring-identity colour:
`rgb = base_rgb * (floor + (1 - floor) * wedge)`, `floor` default 0.15. Sent with the existing switch-RGB SysEx
block (no firmware change).

**F2b — Mapping profiles from real scripts.** Read `arc-usage-survey.md` and `arc-scripts.txt` (30 real arc
scripts). Add a `seam` option to the mapping (`south` default, `north`, or a degree value): `compress`
generalises to `phi = 0.75 * wrap(theta - seam_deg - 180)`-style placement so the circle is cut at the seam
angle; `seam=north` puts a loop start at LED 1 and the loop end at LED 11 (good for style B), `seam=south` keeps
north at the top (good for style A). Add per-script profiles keyed by `norns.state.name` in `lib/profiles.lua`:
`{ [ring] = { map = "compress"|"crop"|"fit", seam = ..., fit = {start_deg, span_deg}, gain = ..., gamma = ... },
default = {...} }`, loaded at script init (`script_pre_init`), editable from the mod menu, saved in the data
folder.
Task (research, no norns needed): for each of the 30 scripts in `arc-scripts.txt`, clone it, locate every arc
draw call, classify each ring as style A-F, extract start angle / span / offsets, and write
`docs/arc-profiles.md` (table: script, ring, style, start_deg, span_deg, notes) plus a first `lib/profiles.lua`.
Max 15 lines of report per batch of 10 scripts. Do not guess: quote the line numbers.
Initial defaults to ship (architect's guess, to be corrected by the survey): A -> `compress` seam south;
B -> `compress` seam north; C/E -> `fit` start 200 span 300; D -> `compress`.
Later (only if the user asks): auto-learn of `fit` by observing which angles a script lights, with hysteresis.

**F3 — Integrate** into BRIEF.md Phases 2-5: Phase 3 sends `03 ii l0..l10` blocks (only for rings whose 11-value
vector changed, coalesced, <= 7 blocks per message, rate limited by the budget) instead of positional CCs. RGB
colour keeps carrying ring identity/intensity. On exit/leave-native nothing extra is needed (reset clears the
mask).

## 5. Report extras for this track

Always include: flash/RAM sizes from `avr-size`, the exact commit hash of the firmware repo, and the hex file
name. Do not change anything else in the firmware (no refactors, no formatting changes, no other features).

