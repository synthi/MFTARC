# Hardware probes (Phase 0 / F1)

Python 3, `mido` + `python-rtmidi`, run on the Mac with the MFT plugged in
directly (no hub). None of this needs norns.

```
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements.txt
```

**Python version**: use 3.12 or 3.13. On Python 3.15 `python-rtmidi` has no
wheel and its source build fails on macOS 26 (`RtMidi.cpp: sem_timedwait
undeclared`). Verified working here: `python3.12` + mido + python-rtmidi
(rtmidi 5.0.0).


Then, one at a time:

| probe | what it does | needs |
|-------|--------------|-------|
| `p01_ports.py` | lists ports, finds the MFT | stock fw |
| `p02_native.py [s]` | enters native, logs 20 s of input, summarises CC map | stock fw |
| `p03_ring_sweep.py` | sweeps knob 1 through 0..127 for each of the 4 styles | stock fw |
| `p04_live_turn.py [s]` | 100 Hz redraw while you turn the same knob | stock fw |
| `p05_throughput.py` | 4 rings at 30/60/120/250 msg/s | stock fw |
| `p06_delta_stats.py [s]` | |delta| histogram, raw vs velocity ss=3/17 | stock fw |
| `p07_batch.py` | 16 indicator blocks + 16 RGB blocks in one message each | stock fw |
| `p08_leave.py` | leaves native mode, checks the banks come back | stock fw |
| `p09_multiplex.py [K] [hz]` | optional: K fake dots by cycling one dot | stock fw |
| `p10_ring_frame.py [--ring N]` | per-LED frames, phases (a)..(g) | **patched fw** |

Notes
- All probes send "leave native" on exit. If one is interrupted (Ctrl-C) or
  crashes, run `p08_leave.py` or replug the MFT.
- Channel numbering: the firmware's system channel 4 is status `0xB3`, i.e.
  mido `channel=3`. `common.py` sets `SYS_CH = 3` (0-based) — do not confuse
  this with the 1-based MIDI channel number.
- `p07` builds 86-byte messages; the firmware SysEx buffer is 127 bytes, so
  16 blocks is fine and 25 blocks (131 bytes) would be rejected.
- `p10` needs the firmware built from `447e4e0` + `fw/ring-frame.patch`
  (`build_firmware.sh` in that clone prints the sizes).
- Record every result in `../../docs/probe-results.md`.
