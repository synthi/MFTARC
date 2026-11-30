# LED levels: what the hardware really does

Measured from the firmware source and confirmed on the unit (see `probe-results.md`, p13).

## The chain

`set_indicator_levels()` (stock firmware, `display_driver.c`) does

    lv = level * 80 >> 7        // NUM_OF_FRAMES = 2560/32 = 80

so the PWM duty is **linear in `level`**, with integer truncation:

    duty(level) = floor(level * 80 / 128) / 80

| level | duty | perceived |
|---|---|---|
| 0 | 0 % | 0 % |
| **1** | **0 %** | **off** |
| 2 | 1.25 % | 13.6 % |
| 8 | 6.25 % | 28.4 % |
| 16 | 12.5 % | 38.9 % |
| 32 | 25 % | 53.3 % |
| 40 | 31.25 % | **58.9 %** |
| 64 | 50 % | 73.0 % |
| 80 | 62.5 % | 80.8 % |
| 96 | 75 % | 87.7 % |
| 127 | 98.75 % | 99.4 % |

`perceived = duty^(1/2.2)` (eye gamma). The last column is why "level 40" looks only
slightly dimmer than 127: it is 59 % of the perceived brightness, not 31 %.

## Two hard limits

1. **Level 1 is black.** The truncation eats it. The first visible step is level 2, and it is
   already 13.6 % perceived. There is nothing between "off" and 14 %.
2. **Only ~80 distinct steps exist**, and the top of the range is compressed: 96 -> 127 buys
   11 % of perceived brightness.

Therefore:

- never send level 1; `lib/led_curve.lua` raises any non-zero result to 2;
- a fade to black jumps from 14 % to 0 (hardware, nothing to do about it);
- 16 arc levels cannot be mapped to 16 equal *duty* steps.

## The curve in the mod

`level = floor + (ceiling - floor) * shape(v)`, `v` 0..1, `v = 0 -> 0` (off).

- `curve = "gamma"` (default): `v^2.2`, the inverse of the eye curve -> visually even steps.
  This is the curve the firmware brief asks for; 2.2 is the value the table above implies.
- `curve = "linear"`: light proportional to `v`. Top end looks compressed.
- `exp`, `exp soft`, `exp hard`: `(e^(g v) - 1)/(e^g - 1)` with g = 2.2, 1.2, 4.0. Only
  `exp hard` is darker than gamma; the other two are brighter.
- `antilog`, `anti gamma`: bright at the bottom, flat at the top (most of the ring lit).
- `sigmoid`, `contrast`, `contrast soft`, `contrast hard`: S shapes. `contrast*` push the
  extremes away from 0.5 by more than the smoothstep `sigmoid`.
- `log`: bright, mild, kept as a reference.
- Names are canonicalised (`exp soft` == `exp_soft`), so the menu, the config file and the
  render path cannot disagree (`led_curve.canon`).
- `floor` / `ceiling` **rescale** the output window instead of clamping it, so a dim ring keeps
  its full resolution inside a narrower range.

## Consequences for contrast (probe p13)

p13 found that a moving peak must stay at or below level 80 to leave room for fixed markers at
127. In perceived terms 80 is 80.8 % vs 99.4 %: ratio 1.23. The minimum clearly distinguishable
ratio measured was about 1.2, so the rule becomes:

- `marker_level = 127` (99.4 %)
- `moving_level = 78` for ratio 1.25 (79.3 %) -- `ring_render.moving_level(1.25)`

The old "80" was simply `moving_level(1.23)`; the parameter is now explicit and configurable.
