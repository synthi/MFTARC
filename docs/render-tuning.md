# Render tuning (F2c)

The five adjustments agreed after the first renderer review, all parameterised, all with
tests. Defaults are in `lib/config.lua`; every one can be changed without touching code.

## 1. Smoothing in time, not per tick

`a = 1 - exp(-dt/tau)`, with `tau_attack = 15 ms` and `tau_release = 90 ms` by default, and
`dt` measured from the previous output tick (clamped to 4..200 ms). Applied to the **linear
light** of each LED, i.e. after the splat and before `led_curve`.

Why it matters: a per-tick alpha depends on the tick rate, so a drop from 60 to 30 fps
silently doubles the smoothing. With times, 20 ticks at 60 Hz and 10 at 30 Hz give the same
value - there is a test for exactly that (`render_fx_spec`, "30 fps x10 == 60 fps x20").

Attack faster than release gives no lag on a moving peak while a released value persists,
which also hides scripts that only redraw at 30 fps.

**An identical frame is not recomputed.** `render` compares the 64 cells with the previous
frame and, if nothing changed and the smoothing has settled, returns the previous output with
`out.recomputed = false` (the mod then queues nothing). Two exceptions: while smoothing is in
flight, and when dithering is on (it must keep alternating).

## 2. The first visible step

The chain has two gammas and they multiply: `splat` turns an arc level into light with
`(level/15)^gamma` (2.0), and `led_curve` turns light into an MFT level with the inverse eye
curve. At the bottom they still hit the hardware wall: one arc cell at level 1 is 0.004 of
light, which rounds to level 0 = **black**, even though level 1 on a real arc is ~31%
perceived brightness.

Fixed in `led_curve.level`: **any non-zero light returns at least level 2** (1.25% duty,
~14% perceived). Zero still means off. There is nothing dimmer available - level 1 is
physically dark - so level 2 is the floor of the whole chain (`docs/led-levels.md`).

`dither = true` is the opt-in refinement: temporal error diffusion per LED, applied to the
unrounded level, so a wanted 1.5 comes out as 0,2,2,2,0,2... and the eye averages it. It
needs >= 60 Hz and is **off by default**; compare it by eye against p13 before enabling it
(it also costs the identical-frame shortcut). The firmware is not involved.

## 3. Splat kernel

`kernel = "linear"` (default) or `"cosine"`, where the weight that goes to the second of the
two neighbouring LEDs is `w = 0.5*(1-cos(pi*t))` instead of `t`. Both conserve light
(tested). Cosine is sharper at the cell edges: at `t = 0.25` it gives 0.146 to the far LED
instead of 0.25. **Linear stays the default until it is compared on the unit.**

## 4. Comet and widening are in degrees

`tail_deg` (default 0 = off) is a one-sided exponential smear *behind* the light,
`exp(-d/(tail/3))` with `d` in degrees, `comet_dir = -1` trailing a clockwise motion. 80 deg
is about three LEDs, and beyond that the trail is under 5%, so the cap is ~80 deg.

`blur_deg` is a symmetric gaussian of `sigma` degrees, normalised so a uniform ring stays
uniform. Neither ever takes an LED count: the geometry (11 LEDs over 270 deg) can change
without changing the look.

## 5. The input path is not smoothed

`delta` and `key` are delivered as they arrive, scaled (`scale = 8`, optional acceleration)
and nothing else: no filtering, no debouncing, no averaging. All shaping happens on the way
out. `key_n = "one"` sends `key(1, z)` because that is what an arc 2025 reports (see the C
quote in "Phase 2" of `docs/arc-usage-survey.md`); `key_n = "ring"` sends the ring index
instead for scripts written for a hypothetical four-button arc.

## 6. Lifecycle: blank delay and keepalive

`blank_delay` (0.25 s) holds an empty frame back so that `Arc.cleanup()`'s `all(0)` cannot
flash the panel black between scripts; the next script's `init()` cancels it.

The firmware sleeps its panel after `Sleep` minutes without MIDI, and
`reset_idle_timer()` runs at the top of `native_mode_handle_sysex_command()`
(`src/native_mode.c:298`), so the mod resends **the frame already on the screen** every
`KEEPALIVE_S = 5` s when nothing else was sent. It never re-sends `enter` (that resets the
panel configuration), the picture is identical so it is idempotent, and it sends nothing if
nothing was ever drawn. `idle_minutes` (default **0 = never stop**) lets the device sleep
after that many minutes without a change or an input: `m.status()` then reports
`keepalive idle-off`.

The two system hooks cover the rest of the lifecycle. `SYSTEM > SLEEP` is a fresh start when
the unit comes back, and the panel may have kept the old picture or lost it while the display
was off, so `hook.system_post_startup` re-arms the mod and calls `repaint()`: the queue's
dedupe and `ring_render`'s identical-frame memo are both dropped, and all sixteen rings are
sent again (frames and smoothed levels are untouched, so nothing jumps). `hook.system_pre_shutdown`
writes the settings file, so `SYSTEM > SLEEP` never costs an edit.

**A parameter that changes from outside the panel does not repaint anything by itself.** norns
maps a MIDI CC to `params:set` (`lua/core/menu/params.lua:736-742`, no `silent`), the action
runs, and the only redraw in that path is the *menu*'s. Scripts that draw their arc on demand
(NDLS paints it only when `crops.dirty.arc` is true) therefore keep the old picture while the
value moves underneath, until some other input causes a redraw — which looks exactly like a
dead arc. The mod wraps `ParamSet.set`/`set_raw` once per parameter set and marks
`crops.dirty.arc` when a value changes; the parameters' own actions still run, and `silent`
writes (`mparams.sync`, pset loads) are left alone.


## Measured cost (host estimate)

`tools/bench_hot_path.lua`, Lua 5.4 on a Macbook, 4 rings, one bar + one dot per ring,
2000 ticks:

```
233 us per tick   (58 us per ring)   1.40 % of a 60 Hz frame
1 byte allocated per tick           (was 4154 before the preallocated path)
0.05 bytes per render               (the render path allocates nothing)
```

Nothing in the output tick creates a table any more. Each ring owns two 11-byte tables that
are overwritten in place (the pending vector and the vector on screen), each batch size owns
one prebuilt SysEx buffer that is refilled and handed to `dev:send`, and `_norns.midi_send`
copies those bytes into a C buffer before returning (`weaver.cc`), so the same buffer can be
reused on the next tick. The only allocation left is architecture-dependent news: the first
frames resize the queue's small order/keys arrays.

**A ring is only sent when its 11 levels (after smoothing) differ from what is on the
panel.** With static content the tick therefore sends nothing: `render` returns
`recomputed = false` for an unchanged frame with settled smoothing, and even if it did not,
the queue drops a vector equal to the last one sent. What still runs is the keepalive
(below).

**The authoritative numbers are the ones printed on the norns itself**, from
`scripts/mft_arc_test.lua`: ENC 1 is `os.clock()` over 600 render ticks (device detached),
ENC 2 animates all 16 rings for 10 s on the real path and samples
`collectgarbage("count")` once per second *after a full collection*, i.e. the live set, with
the first and second halves compared. Both print to maiden.

