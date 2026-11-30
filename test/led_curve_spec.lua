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

  -- every named curve exists, stays in range, and is monotonic
  for _, name in ipairs(c.names) do
    local prev = -1
    local mono = true
    for i = 0, 200 do
      local lv = c.level(i / 200, { curve = name })
      t.ok(lv >= 0 and lv <= 127, name .. " stays in 0..127")
      if lv < prev then mono = false end
      prev = lv
    end
    t.ok(mono, name .. " is non-decreasing")
    t.eq(c.level(0, { curve = name }), 0, name .. " zero is off")
    t.eq(c.level(1, { curve = name }), 127, name .. " full is ceiling")
  end

  t.eq(c.level(0.25, { curve = "linear" }), 32, "linear quarter")
  t.eq(c.level(0.75, { curve = "linear" }), 95, "linear three quarters")

  -- gamma is the default and matches curve = gamma
  t.eq(c.level(0.5), c.level(0.5, { curve = "gamma" }), "default == gamma")

  -- exp starts brighter than gamma at the bottom (its slope at 0 is g/(e^g-1) > 0)
  local e25 = c.level(0.25, { curve = "exp" })
  local g25 = c.level(0.25, { curve = "gamma" })
  t.ok(e25 > g25, "exp starts brighter than gamma: " .. e25 .. " > " .. g25)
  local e75 = c.level(0.75, { curve = "exp" })
  local g75 = c.level(0.75, { curve = "gamma" })
  t.ok(e75 >= g75, "exp ends at least as bright as gamma: " .. e75 .. " >= " .. g75)

  -- antilog is the mirror: ends full, mid is brighter than gamma
  local a25 = c.level(0.25, { curve = "antilog" })
  t.ok(a25 > g25, "antilog starts brighter than gamma: " .. a25 .. " > " .. g25)
  local a75 = c.level(0.75, { curve = "antilog" })
  t.ok(a75 > g75, "antilog ends brighter than gamma: " .. a75 .. " > " .. g75)

  -- sigmoid is flat at both ends
  local s10 = c.level(0.1, { curve = "sigmoid" })
  local s90 = c.level(0.9, { curve = "sigmoid" })
  t.ok(s10 < c.level(0.1, { curve = "linear" }), "sigmoid is flat at the bottom")
  t.ok(s90 > c.level(0.9, { curve = "linear" }), "sigmoid is flat at the top")

  -- contrast stretches extremes away from the middle
  local c25 = c.level(0.25, { curve = "contrast" })
  local l25 = c.level(0.25, { curve = "linear" })
  local c75 = c.level(0.75, { curve = "contrast" })
  local l75 = c.level(0.75, { curve = "linear" })
  t.ok(c25 < l25, "contrast is darker than linear at the bottom: " .. c25 .. " < " .. l25)
  t.ok(c75 > l75, "contrast is brighter than linear at the top: " .. c75 .. " > " .. l75)

  -- exp hard is the darkest curve, contrast hard the most extreme S
  local eh50 = c.level(0.5, { curve = "exp_hard" })
  local g50 = c.level(0.5, { curve = "gamma" })
  t.ok(eh50 < g50, "exp hard is darker than gamma in the middle: " .. eh50 .. " < " .. g50)
  local ch25 = c.level(0.25, { curve = "contrast_hard" })
  local ch75 = c.level(0.75, { curve = "contrast_hard" })
  t.ok(ch25 < c25, "contrast hard goes lower than contrast: " .. ch25 .. " < " .. c25)
  t.ok(ch75 > c75, "and higher at the top: " .. ch75 .. " > " .. c75)
  local cs50 = c.level(0.5, { curve = "contrast_soft" })
  t.eq(cs50, c.level(0.5, { curve = "contrast" }), "every contrast curve keeps 0.5 at 0.5")

  -- every offered name is a real curve, and every curve name round-trips through canon
  for _, name in ipairs({ "linear", "gamma", "exp", "exp_soft", "exp_hard", "antilog",
                          "anti_gamma", "sigmoid", "contrast", "contrast_soft",
                          "contrast_hard", "log" }) do
    t.eq(c.canon(name), name, name .. " is canonical")
    t.ok(c.SHAPES[name] ~= nil, name .. " has a shape")
  end
  t.eq(c.canon("exp soft"), "exp_soft", "menu spelling maps to the canonical name")
  t.eq(c.canon("Exp  Hard"), "exp_hard", "case and extra spaces do not matter")
  t.eq(c.canon("nonsense"), nil, "unknown names are rejected")
  -- the render path gets the same answer whether cfg held "exp soft" or "exp_soft"
  t.eq(c.level(0.3, { curve = "exp soft" }), c.level(0.3, { curve = "exp_soft" }),
    "spelling does not change the output")
end
