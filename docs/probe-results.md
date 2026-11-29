# Probe results

Fill after running each probe with the MFT connected. One row per probe:
PASS / FAIL, the numbers the probe printed, and anything you saw that the
script cannot know (flicker, lag, brightness).

Firmware flashed during these runs: .......................... (hex name, date)

| probe | PASS/FAIL | numbers | notes |
|-------|-----------|---------|-------|
| p01 ports |  |  |  |
| p02 native input |  |  |  |
| p03 ring sweep |  |  |  |
| p04 live turn |  |  |  |
| p05 throughput |  |  |  |
| p06 delta stats |  |  |  |
| p07 batch |  |  |  |
| p08 leave |  |  |  |
| p09 multiplex (optional) |  |  |  |
| p10 ring frame (patched fw) |  |  |  |

## Open questions

- system channel observed by p02: .....
- does the ring keep following at 100 Hz while turning (p04): .....
- highest comfortable message rate (p05): .....
- |delta| in raw mode / velocity ss=17 (p06): .....
- per-LED frames: any flicker or tearing (p10): .....
