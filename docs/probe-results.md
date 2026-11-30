# Probe results

FW: mft-447e4e0-ring-frame.hex (commit 51fa26f), flashed 2026-11-29.
Host: macOS 26, py3.12, mido 1.3.3, rtmidi 5.0.0, direct USB, no hub.

| probe | r | numbers | notes |
|---|---|---|---|
| p01 ports | PASS | MFT in+out | also sees norns virtual, 16n |
| p02 input | PASS | 701 msgs, ch 0xB3, twist 64..79 press 80..95 side 96..98 99..101, all 16/16 | values 62..66 |
| p02c left | PASS | 96,97,98, 127 down / 0 up | left column confirmed |
| p03 sweep | PASS | 4 styles x 128 pos, 5.1 s each, 0.0 ms | dot/bar/blend/spread ok, pos 0 = off |
| p04 live | PASS | 1495 pos 99.6/s, 3 late slots (32.6 ms), 1669 turns in 15 s | no freeze while turning |
| p05 rate | PASS | 30/60/120/250 exact, 0 late slots at 250 | all phases smooth |
| p06 deltas | PASS | see table | raw fine grain, velocity multiplies |
| p07 batch | PASS | 86 B msgs, 16/16 rings + 16/16 RGB | first run died before sending (probe bug) |
| p08 leave | PASS | | bank display came back |
| p09 mux | not run | | optional, superseded by p10 |
| p10 frames | PASS | 600 frames 60 Hz 0.0 ms; 4 rings 600 msgs 0.0 ms; 473 turns streaming | 11 LEDs, single walk, ramp, blob |
| p11 mix | PASS | 4 alternations, restored | positional returned as DOT (1 LED), type was default |

p06 |delta| histogram (5 s per cell):

| mode | slow | fast |
|---|---|---|
| raw | 1:151 | 1:620 2:62 |
| velocity ss=3 | 1:87 2:8 3:39 | 1:25 2:2 3:498 6:102 |
| velocity ss=17 | 1:62 2:5 3:57 5:1 6:19 8:2 10:5 13:4 17:36 34:11 | 1:35 2:3 3:5 4:1 5:2 6:4 7:12 8:13 10:22 13:35 17:370 34:117 |

## Findings that change the design

1. Sleep mode blanks the MFT, and only PHYSICAL input wakes it.
   `main.c:82-88`: idle_timer >= sleep_timeout_minutes*60000 -> sleep_mode_active,
   clear_display_buffer(). `display_driver.c:1278-1286` case 0 = lights off, run
   every loop while asleep instead of update_encoder_display().
   reset_idle_timer() callers: `encoders.c:942` (turn), `encoders.c:1323` (press),
   `side_switch.c:211` (side), `config.c:110` (global config SysEx only).
   => host MIDI (CC or native enc config) does NOT wake it: a static arc level
      goes dark and stays dark until the user touches the device.
   => decide: document Sleep = Never in the MFU, and/or patch
      native_mode_handle_sysex_command to reset the idle timer, plus a keepalive.

2. Entering native mode blanks everything by design.
   `native_mode.c:214-223` resets ring_raw_mask and all configs; the defaults are
   {0,0,0} (`native_mode.c:97,107`) = DOT + value 0 + RGB black.
   => the mod must draw immediately after enter_native, or there is a black flash.

3. max_step is a per-tick multiplier, not a cap: value = 64 + delta*step, so
   ss=17 emitted +-34. Never assume abs(delta) == 1.

4. Drawing does not starve input: 1669 turns in 15 s while drawing at 100 Hz,
   and 473 turns while three rings ran at 60 fps.

5. 250 msg/s is accepted with zero host-side lateness: 60 fps everywhere is cheap.

6. A killed probe leaves the device in native mode. Every script needs
   try/finally + SIGTERM (p07, p10, p11 do).

## Open questions (answered)

- system channel seen by p02: `0xB3` (MIDI channel 4, mido index 3).
- ring keeps following at 100 Hz while turning (p04): yes, no freeze.
- highest comfortable rate (p05): 250 msg/s; untested above.
- abs(delta) raw / velocity ss=17 (p06): 1..2 / 1..34.
- per-LED frames flicker or tearing (p10): none seen at 60 fps, also with 4 rings.
- ring geometry (p15): 11 LEDs on a 270° pot arc, 27° per step, `angle_k = -135 + 27*k`
  degrees clockwise from 12 o'clock. LED 0 = 7:30, LED 2 = 8:42, LED 5 = 12:00, LED 8 = 3:18,
  LED 10 = 4:30, and 90° empty at the bottom. The operator walked a single LED from index 0 to
  10 (started at 7, ran clockwise, skipped the bottom) and then saw the 2/5/8 triad at
  9-12-3 "but 9 and 3 not exact", which is the 9° inset this table predicts. Cross-checks: the
  stock firmware centres on `0x0400` = bit 10 of bits 5..15 (display_driver.c, and the comment
  "non-blended detent display does not use 12 o'clock white LED"), and the vendor calls the
  sweep "the standard 270º arc of a standard fixed pot".
- contrast ceiling (p13 A): with fixed markers at 127, a moving peak of 112 hides them and 96
  almost hides them; 80 and 64 stay distinct. Practical ceiling for a moving element: 80.
- static frames after streaming (p14): a static frame draws before, during and after a 60 fps
  stream, so nothing about streaming breaks static redraws. p13's "phase B did not draw" was a
  bad briefing, not a firmware fault: the two dots were at 7h and 9h (LED 0 and LED 2) and the
  briefing sent the operator to look at 12h and 2h.
- sleep (F1.5): two `reset_idle_timer()` calls in native mode (SysEx handler + positional CC)
  make host traffic wake and hold the panel. text 53330 -> 53342, bss unchanged.
- sleep is easy to misread, and we misread it for two runs. Read live over the SysEx config pull
  (`p12c_config.py`), this unit reports field 36 `sleep_timeout_index = 1` and field 37
  `sleep_animation = 1`. One minute of silence sends the panel to sleep, and `sleep_frame()` case 1
  runs `rainbow_wave_frame()`: the white rings go dark but the RGB LEDs under the knobs sweep
  colours, so the panel looks awake. Judge sleep by the white rings, never by the RGB LEDs.
  `clear_display_buffer()` is a `memset(0xFF)`, i.e. all off. Set Sleep Animation to lights off
  (field 37 = 0) when a fully dark panel is wanted.
- `sleep_timeout_map` (`display_driver.c:1274`) is `{0,1,3,5,10,20,30,60}` minutes, so index 0 is
  never, not one minute. An unwritten EEPROM byte reads `0xFF`, `timeout_index > 7` clamps to
  index 0, and that also means never.
- leaving the Midi Fighter Utility open prevents sleep: `config.c:110` calls `reset_idle_timer()`
  from the config handler, so every config read restarts the count.
- post-flash enumeration: right after the Midi Fighter Utility writes a new hex the device can
  appear in CoreMIDI as the generic `Dispositivo MIDI USB` instead of `Midi Fighter Twister`.
  It is the same unit, in a transient state; replug it once and the real name is back. Anything
  that matches the port by name has to run after that, or it reports "device not found".

## p12 sleep sequence (verified on hardware, keepalive firmware)

Five phases, all passed with Sleep = 1 min (field 36 = 1, confirmed by `p12c_config.py`) and the
Midi Fighter Utility closed:

1. static frame, then 120 s of silence -> rings dark at about 60 s, RGB wave running.
2. resend the SAME frame -> wakes, same picture, no flicker.
3. keepalive every 5 s for 90 s (18 frames) -> never slept.
4. silence again for 120 s -> dark at about 60 s.
5. one frame -> wakes.

Consequences: a 5 s keepalive has 12x margin against a 1 min timeout, and a missed keepalive is
self healing because the next frame wakes the panel. Nothing in the mod needs to poll sleep state.

Method note: the first version of p12 waited 70 s against a 60 s timeout, so the asleep state
lasted 10 s and the operator never saw it. That produced a false "the panel does not sleep" twice
before `p12d_static.py` (static frame, ports closed, no host at all) proved that native mode does
sleep. A silent window must be at least twice the timeout.

## Not yet verified

- nothing on the firmware side: F0, F1 and F1.5 are closed.
