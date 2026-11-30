# X-Touch Mini as an arc: parked

Checked on 2026-11-30 against the official *X-TOUCH MINI Quick Start Guide*, MIDI Map
(p. 16). No unit was on the bench, so everything below comes from the manufacturer's
tables, not from a probe. **Parked by decision**: the panel cannot show what `mft_arc`
draws. This file exists so the question does not have to be researched from zero if the
idea comes back.

## The answer in one paragraph

The X-Touch Mini ring is **13 single-colour LEDs per encoder**, and every value that
reaches them is an **on / off / blink pattern**: there is no per-LED intensity in standard
mode, and none in Mackie (MC) mode either. Almost everything that makes the Twister ring
look like a monome arc depends on that intensity:

| what `mft_arc` does today | needs | X-Touch Mini |
|---|---|---|
| anti-aliased cell edges (`kernel = linear` / `cosine`) | 0..127 per LED | **no** |
| level curves (`gamma`, `exp hard`, `sigmoid`, ...) | levels above 1 | **no**, on/off only |
| comet tail / blur (`tail_deg`, `blur_deg`) | a *dim* LED behind the peak | **no** |
| per-row colour (`arc N colour`) | RGB per knob | **no**, monochrome |
| per-row brightness (`arc N led brightness`) | a level scale per knob | **no** |
| dither (`dither = true`) | two nearby levels to alternate | **no** |
| a 64-cell frame | 64 addressable cells per ring | **no**, 13 |
| four arcs, 1:1 | 4 independent rings | yes |
| the arc key | one button | yes (buttons send note/CC) |

So a port would be a **different renderer**, not a port of this one: 64 cells become 13
binary cells, and "how bright" becomes "how many".

## What standard mode actually exposes

Two separate things, easy to confuse:

1. **Ring behaviour**, per encoder, written to CC 1..8 (one *value*, not a stream):
   `0 = Single`, `1 = Pan`, `2 = Fan`, `3 = Spread`, `4 = Trim`, `5-127 ignored`.
   Those are five *presentations* the firmware draws by itself from the encoder position.
   Not a drawing primitive: you pick one and the meter is computed for you.
2. **Ring remote control**, encoders 1..8 = **CC 9..16** (`GLOBAL CH`):
   `0 = all LEDs off`, `1..13 = LED 1 (left) .. LED 13 (right) on`,
   `14..26 = the same 13 blinking`, `27 = all LEDs on`, `28 = all blinking`,
   `29..127 ignored`.

Item 2 is the usable one: one CC per ring, one number in 0..28. In practice it gives
"LEDs 1..N on" (a bar from the left) and, with `27` or by writing N first, a bar from the
right. What it cannot give is "LED 7 at 40 %", which is the whole basis of every level
this mod sends.

## What MC (Mackie) mode exposes

The same 13 LEDs, addressed by note numbers per ring instead of CCs. The MC-mode ring chart
lists **11 usable positions per ring** rather than 13 (the centre pair is not part of the
meter scheme), and the value is still a *segment count*, not a level. Switching mode
therefore unlocks nothing: it only changes which numbers get written.

## If it is ever resumed

Reusable as it stands:

- `lib/arc_frame.lua` — the 64-cell segment overlap (`Arc:segment` reimplemented verbatim),
  independent of the output device;
- `lib/arc_map.lua` — ring index -> physical row/column, plus the `seam` handling;
- the whole virtual-arc machinery in `lib/mod.lua` — `_norns.arc.add`, the four vports,
  re-arming on `script_post_init`, the allocation-free SysEx path. Swapping the output
  module is what makes it another panel.

Throw away, do not port: `lib/led_curve.lua`, `lib/ring_render.lua` (kernels, tails, blur,
dither), the per-row colour/level subsystem and the `led curve` menu entry.

New, roughly 200 lines: `lib/xtouch_frame.lua` (64 binary cells -> 13: threshold a cell at
half a ring step, decide the lit run, emit start/length) and an output module that sends
CC 9..16 with `1..13` / `27` / `0` and sets the `Single` behaviour once at init.

Phases: **P1** frame math plus host tests built from the manual's tables above; **P2** MIDI
output and device detection (the name `X-TOUCH MINI` contains no "twister", so
`match_name` would need a second entry); **P3** a hardware run with an adapted
`mft_arc_test`; **P4** decide whether 13 binary LEDs are worth having at all.

## Open questions (no unit to answer them)

- In MC mode, is the segment count the note *velocity* or the note number, and does the
  11-position meter clamp or wrap at the ends?
- Do CC 9..16 follow the encoder's own channel when the eight encoders are spread over
  different channels, or always `GLOBAL CH` as the manual labels them?
- Do the rings hold their last state when MIDI stops? The Twister needs a keepalive
  (`idle_minutes`, 5 s), and nothing in the manual suggests the X-Touch Mini behaves
  differently.
