-- test/ring_render_spec.lua -- 64 cells -> 11 LEDs, per BRIEF_FIRMWARE.md F2.

local rr = require("ring_render")

local function dot(pos, v)
  local f = {}
  for i = 1, 64 do f[i] = 0 end
  f[pos] = v or 15
  return f
end

local function full(v)
  local f = {}
  for i = 1, 64 do f[i] = v or 15 end
  return f
end

local function sum(t, n)
  local s = 0
  for k = 1, n or 11 do s = s + t[k] end
  return s
end

local function argmax(t, n)
  local best, bi = -1, 0
  for k = 1, n or 11 do
    if t[k] > best then best, bi = t[k], k end
  end
  return bi, best
end

return function()
  -- geometry table
  t.eq(#rr.DEFAULT_ANGLES, 11, "11 LEDs")
  t.eq(rr.DEFAULT_ANGLES[1], -135, "LED 1 at -135")
  t.eq(rr.DEFAULT_ANGLES[6], 0, "LED 6 at 12 o'clock")
  t.eq(rr.DEFAULT_ANGLES[11], 135, "LED 11 at +135")
  t.eq(rr.seam_deg("south"), 180, "seam south")
  t.eq(rr.seam_deg("north"), 0, "seam north")
  t.eq(rr.seam_deg(90), 90, "seam in degrees")

  -- empty / full
  local out, wedge = rr.render(dot(1, 0))
  t.eq(sum(out), 0, "empty frame -> zeros")
  t.eq(wedge, 0, "empty frame -> wedge 0")

  out = rr.render(full())
  for k = 1, 11 do t.eq(out[k], 127, "full frame -> 127 at LED " .. k) end

  -- a dot at the top lands on LED 6
  out = rr.render(dot(1))
  local bi, bv = argmax(out)
  t.eq(bi, 6, "north dot lands on LED 6")
  t.ok(bv > 100, "north dot is bright")
  t.ok(out[5] < 20 and out[7] < 20, "north dot barely touches its neighbours")

  -- energy conservation: linear light is preserved by the splat, except within half a
  -- band of the gap edges, where the end LEDs are compensated (see default_end_gain)
  local st, acc = {}, {}
  local const_light = true
  for i = 1, 64 do
    rr.splat(dot(i), {}, acc)
    local s = sum(acc)
    local theta = (i - 0.5) * 360 / 64
    if theta > 180 then theta = theta - 360 end
    local phi = 0.75 * theta
    if s < 0.999 or s > 2.001 then const_light = false end
    if math.abs(phi) <= 108 and math.abs(s - 1) > 1e-9 then const_light = false end
  end
  t.ok(const_light, "a dot sums to 1.0 of light away from the gap edges")

  -- a uniform ring must render uniform: without the end compensation the two LEDs next
  -- to the gap come out at half brightness
  local soft = {}
  for i = 1, 64 do soft[i] = 3 end
  out = rr.render(soft)
  local lo, hi = 999, -1
  for k = 1, 11 do
    if out[k] < lo then lo = out[k] end
    if out[k] > hi then hi = out[k] end
  end
  t.ok(lo > 0 and hi - lo <= 1, "uniform ring -> uniform LEDs (" .. lo .. ".." .. hi .. ")")

  -- monotonic centre of mass, walking clockwise from south through north to south
  -- (i = 33..64 then 1..32 => theta -177 .. +177)
  local prev_com, mono = -1e9, true
  for step = 0, 63 do
    local i = ((32 + step) % 64) + 1
    rr.splat(dot(i), {}, acc)
    local num, den = 0, 0
    for k = 1, 11 do
      num = num + rr.DEFAULT_ANGLES[k] * acc[k]
      den = den + acc[k]
    end
    local com = num / den
    if com < prev_com - 1e-9 then mono = false end
    prev_com = com
  end
  t.ok(mono, "centre of mass moves monotonically clockwise")

  -- crop: the south wedge feeds the bottom pixel, not the ring
  out, wedge = rr.render(dot(32), { map = "crop" })
  t.eq(wedge, 1, "crop: south dot -> wedge 1")
  t.eq(sum(out), 0, "crop: south dot leaves the ring dark")
  out, wedge = rr.render(dot(1), { map = "crop" })
  t.eq(wedge, 0, "crop: north dot does not touch the wedge")
  t.eq(argmax(out), 6, "crop: north dot still on LED 6")

  -- compress keeps north at the top and puts the cut in the gap
  out = rr.render(dot(32))
  t.eq(argmax(out), 11, "compress: cell 32 (south) lands on LED 11")
  out = rr.render(dot(33))
  t.eq(argmax(out), 1, "compress: cell 33 (south) lands on LED 1")

  -- fit: an interval mapped onto the full arc, cells outside dropped
  out = rr.render(dot(17), { map = "fit", fit = { 0, 180 } })
  t.eq(argmax(out), 6, "fit: 90 deg lands at 12 o'clock")
  out, wedge = rr.render(dot(40), { map = "fit", fit = { 0, 180 } })
  t.eq(sum(out), 0, "fit: cell outside the interval is dropped")
  t.eq(wedge, 0, "fit: dropped cells do not feed the wedge")

  -- gap policy with a ring narrower than 270 deg
  local narrow = { -100, -80, 0, 80, 100 }
  local acc2 = {}
  rr.splat(dot(26), { led_angles = narrow }, acc2) -- phi ~ 107.6 > 100
  t.ok(acc2[5] > 0.9 and acc2[1] < 0.1, "gap split: nearest end LED takes it")
  acc2 = {}
  rr.splat(dot(26), { led_angles = narrow, gap_policy = "drop" }, acc2)
  t.eq(sum(acc2, 5), 0, "gap drop: nothing lit")

  -- level window and EMA
  out = rr.render(full(), { ceiling = 80 })
  t.eq(out[1], 80, "ceiling rescales the output range")

  local s2 = {}
  out = rr.render(dot(1), { ema = 0.6, curve = "linear" }, s2)
  t.eq(out[6], 70, "ema: first tick is 60% of the target")
  out = rr.render(dot(1), { ema = 0.6, curve = "linear" }, s2)
  t.eq(out[6], 98, "ema: converges towards the target")

  -- moving vs marker levels (contrast measured in p13)
  t.eq(rr.marker_level(), 127, "marker level is full")
  t.eq(rr.moving_level(1.25, 127), 78, "moving peak 1.25x dimmer -> level 78")
end
