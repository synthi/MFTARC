-- test/led_curve_spec.lua -- level <-> light, against the measured hardware facts.

local c = require("led_curve")

return function()
  -- duty(level) = floor(level*80/128)/80
  t.eq(c.duty(0), 0, "duty 0")
  t.eq(c.duty(1), 0, "level 1 is dark (truncation)")
  t.near(c.duty(2), 1 / 80, 1e-12, "level 2 is the first PWM step")
  t.near(c.duty(40), 25 / 80, 1e-12, "level 40 = 31.25% duty")
  t.near(c.duty(127), 79 / 80, 1e-12, "level 127 = 98.75% duty")
  t.eq(c.duty(128), 79 / 80, "above max clamps")

  -- perceived = duty^(1/2.2)
  t.near(c.perceived(2), 0.1365, 0.002, "level 2 looks like 14%")
  t.near(c.perceived(16), 0.3886, 0.002, "level 16 looks like 39%")
  t.near(c.perceived(40), 0.5894, 0.002, "level 40 looks like 59%, not 31%")
  t.near(c.perceived(64), 0.7299, 0.002, "level 64 looks like 73%")
  t.near(c.perceived(96), 0.8774, 0.002, "level 96 looks like 88%")
  t.near(c.perceived(127), 0.9943, 0.001, "level 127 is full")
  t.eq(c.perceived(1), 0, "level 1 has no light")

  -- level(): 0 is always off, 1 is always the ceiling
  t.eq(c.level(0), 0, "v=0 -> off")
  t.eq(c.level(0, { floor = 20, ceiling = 60 }), 0, "floor never lights v=0")
  t.eq(c.level(1), 127, "v=1 -> 127")
  t.eq(c.level(2), 127, "v>1 clamps to 127")
  t.eq(c.level(-1), 0, "v<0 -> off")
  t.eq(c.level(0 / 0), 0, "NaN -> off")

  -- gamma shape inverts the eye curve: even perceptual steps
  t.eq(c.level(0.5), 28, "gamma 2.2: half travel -> level 28")
  t.near(c.perceived(c.level(0.5)), 0.5, 0.06, "half travel looks like half")
  t.eq(c.level(0.5, { shape = "linear" }), 64, "linear: half travel -> level 64")
  t.eq(c.level(0.5, { shape = "sigmoid" }), 64, "sigmoid: symmetric at the middle")

  -- the cliff: a tiny non-zero value must not land on level 1
  t.eq(c.level(0.01, { shape = "linear" }), 2, "never send level 1")

  -- floor/ceiling rescale, they do not clamp
  t.eq(c.level(0.5, { shape = "linear", floor = 8, ceiling = 40 }), 24,
    "floor/ceiling rescale the range")
  t.eq(c.level(1, { ceiling = 80 }), 80, "ceiling caps the top")
  t.eq(c.level(0.001, { floor = 8, ceiling = 40 }), 8, "floor is the bottom")

  -- monotonic over the whole travel
  local prev, mono = -1, true
  for i = 0, 1000 do
    local lv = c.level(i / 1000)
    if lv < prev then mono = false end
    prev = lv
  end
  t.ok(mono, "level() is non-decreasing")

  -- quantise collapses levels that share a PWM step
  t.eq(c.quantise(0), 0, "quantise 0")
  t.eq(c.quantise(1), 0, "quantise 1 is dark")
  t.eq(c.quantise(3), 2, "quantise 3 -> 2 (same step)")
  t.eq(c.quantise(40), 40, "quantise keeps a step start")
  t.eq(c.quantise(127), 127, "quantise max")

  -- from_perceived inverts perceived (up to the level grid)
  t.eq(c.from_perceived(c.perceived(40)), 40, "round trip 40")
  t.eq(c.from_perceived(c.perceived(127)), 127, "round trip 127")
  t.eq(c.from_perceived(0), 0, "perceived 0 -> off")
  t.eq(c.from_perceived(1), 127, "perceived 1 -> max")

  -- lookup table
  local tab = c.table(15)
  t.eq(tab[0], 0, "table[0] off")
  t.eq(tab[15], 127, "table[15] full")
  t.eq(#c.names > 0, true, "shape names available")
end
