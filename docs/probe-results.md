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
- ring geometry: LED 0 sits at the top, index increases clockwise (operator report).

## Still open

- Sleep policy: MFU setting vs firmware patch vs keepalive.
- Ring geometry must be measured per LED, not assumed: run p10 phase (b) offset
  and note where each LED sits before hardcoding anything in lib/ring_render.lua.
