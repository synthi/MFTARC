-- test/render_fx_spec.lua -- kernel, angular smear, time based smoothing, dither.

local rr = require("ring_render")
local curve = require("led_curve")

local function frame_full(v)
  local f = {}
  for i = 1, 64 do f[i] = v end
  return f
end

local function frame_one(cell, v)
  local f = frame_full(0)
  f[cell] = v
  return f
end

local function sum(t, n)
  local s = 0
  for i = 1, n or 11 do s = s + t[i] end
  return s
end

return function()
  -- kernel ---------------------------------------------------------------
  t.near(rr.kernel_weight(0.25, "linear"), 0.25, 1e-12, "linear w(0.25)")
  t.near(rr.kernel_weight(0.25, "cosine"), 0.5 * (1 - math.cos(math.pi * 0.25)), 1e-12,
    "cosine w(0.25) = 0.5*(1-cos(pi*t))")
  for _, kn in ipairs({ "linear", "cosine" }) do
    t.near(rr.kernel_weight(0, kn), 0, 1e-12, kn .. " w(0) = 0")
    t.near(rr.kernel_weight(1, kn), 1, 1e-12, kn .. " w(1) = 1")
    t.near(rr.kernel_weight(0.5, kn), 0.5, 1e-12, kn .. " w(0.5) = 0.5")
  end
  t.near(rr.kernel_weight(0.25, "nonsense"), 0.25, 1e-12, "unknown kernel falls back to linear")

  -- both kernels conserve light
  local acc = {}
  for _, kn in ipairs({ "linear", "cosine" }) do
    local f = frame_full(0)
    f[10] = 15
    rr.splat(f, { kernel = kn }, acc)
    t.near(sum(acc), 1.0, 1e-9, kn .. ": one cell = 1.0 of light")
  end

  -- angular smear, in degrees ---------------------------------------------
  local st = {}
  local plain = rr.render(frame_one(1, 15), {}, {})
  local same = rr.render(frame_one(1, 15), { tail_deg = 0, blur_deg = 0 }, {})
  t.eq(sum(same), sum(plain), "no smear = identical output")

  -- tail: 80 deg behind a clockwise motion = towards lower LED numbers
  local stt = {}
  local s1 = {}
  rr.splat(frame_one(1, 15), {}, s1)
  local lit_before = {}
  for k = 1, 11 do lit_before[k] = s1[k] end
  rr.smear(s1, { tail_deg = 80 }, stt)
  t.ok(s1[5] > 0.2 and s1[5] < lit_before[6], "tail lights the LED behind the peak")
  t.ok(s1[5] > s1[4] and s1[4] > s1[3], "tail decays with distance")
  t.ok(s1[3] < 0.06, "tail is ~gone after 80 deg (3 LEDs)")

  -- tail direction
  local s2 = {}
  rr.splat(frame_one(1, 15), {}, s2)
  rr.smear(s2, { tail_deg = 80, comet_dir = 1 }, {})
  t.ok(s2[7] > 0.2 and s2[7] < s2[6] + 1, "comet_dir = +1 trails clockwise")

  -- blur: symmetric widening, uniform stays uniform
  local u = frame_full(3)
  local uni = rr.render(u, { blur_deg = 40 }, {})
  local lo, hi = 999, -1
  for k = 1, 11 do
    if uni[k] < lo then lo = uni[k] end
    if uni[k] > hi then hi = uni[k] end
  end
  t.ok(hi - lo <= 1, "blur keeps a uniform ring uniform (" .. lo .. ".." .. hi .. ")")
  local one_no = rr.render(frame_one(2, 15), {}, {})
  local one = rr.render(frame_one(2, 15), { blur_deg = 40 }, {})
  t.eq(one_no[5], 0, "without blur the LED 27 deg away is dark")
  t.ok(one[5] > 0 and one[6] > 0, "blur widens a single cell")

  -- time based smoothing ---------------------------------------------------
  local full = frame_full(15)
  local st_a = {}
  rr.render(full, { tau_attack = 15, tau_release = 90, dt = 1 / 60 }, st_a)
  local a1 = 1 - math.exp(-(1 / 60) / 0.015)
  t.near(st_a.prev[6] / st_a.acc[6], a1, 1e-9, "attack alpha = 1-exp(-dt/tau)")

  -- attack is faster than release
  local st_r = {}
  rr.render(full, { tau_attack = 15, tau_release = 90, dt = 1 / 60 }, st_r)
  local up = st_r.prev[6]
  rr.render(frame_full(0), { tau_attack = 15, tau_release = 90, dt = 1 / 60 }, st_r)
  local down = st_r.prev[6]
  t.ok(up > 0, "attack moved the value up")
  local dropped = up - down
  t.ok(dropped > 0 and dropped < up * 0.5, "release moves slower than attack")

  -- dt independence: same elapsed time gives the same value
  local st30, st60 = {}, {}
  for _ = 1, 10 do
    rr.render(full, { tau_attack = 15, dt = 1 / 30 }, st30)
  end
  for _ = 1, 20 do
    rr.render(full, { tau_attack = 15, dt = 1 / 60 }, st60)
  end
  t.near(st30.prev[6], st60.prev[6], 1e-9, "30 fps x10 == 60 fps x20 after 0.33 s")

  -- converges to the unsmoothed value
  for _ = 1, 120 do
    rr.render(full, { tau_attack = 15, tau_release = 90, dt = 1 / 60 }, st60)
  end
  local plain_full = rr.render(full, {}, {})
  t.eq(st60.out[6], plain_full[6], "smoothing settles on the unsmoothed level")

  -- identical frame is not recomputed -------------------------------------
  local st_s = {}
  local f1 = frame_one(33, 15)
  local o1 = rr.render(f1, {}, st_s)
  t.eq(o1.recomputed, true, "first frame is computed")
  local o2 = rr.render(f1, {}, st_s)
  t.eq(o2.recomputed, false, "identical frame is skipped")
  local o3 = rr.render(frame_one(34, 15), {}, st_s)
  t.eq(o3.recomputed, true, "a changed frame is computed")

  -- while smoothing, an identical frame must keep being recomputed
  local st_w = {}
  local ow1 = rr.render(f1, { tau_attack = 15 }, st_w)
  local ow2 = rr.render(f1, { tau_attack = 15 }, st_w)
  t.eq(ow1.recomputed, true, "smoothing: first tick computed")
  t.eq(ow2.recomputed, true, "smoothing: still in flight -> recomputed")
  for _ = 1, 60 do rr.render(f1, { tau_attack = 15 }, st_w) end
  t.eq(rr.render(f1, { tau_attack = 15 }, st_w).recomputed, false,
    "smoothing: settled -> skipped")

  -- any non-zero light must be visible: with the gamma mapping an arc cell at level 1..3
  -- produces ~0.004 of light, which used to round to black (Claudia's point)
  local function peak_of_cell(v)
    local o = rr.render(frame_one(1, v), {}, {})
    local m = 0
    for k = 1, 11 do if o[k] > m then m = o[k] end end
    return m
  end
  for lv = 1, 4 do
    t.ok(peak_of_cell(lv) >= 2, "arc level " .. lv .. " is visible (not black)")
  end
  t.eq(peak_of_cell(0), 0, "level 0 is still black")

  -- dither ----------------------------------------------------------------
  -- a wanted level of 1.5 is impossible directly: it alternates 0 and 2-3 instead
  local st_probe = {}
  rr.render(full, {}, st_probe)
  local gain15 = (1.5 / 127) / st_probe.acc[6]
  local st_d = {}
  local cfg_d = { dither = true, gain = gain15, curve = "linear" }
  local vals, ones = {}, 0
  for i = 1, 24 do
    local o = rr.render(full, cfg_d, st_d)
    vals[i] = o[6]
    if o[6] == 1 then ones = ones + 1 end
  end
  t.eq(ones, 0, "dither never emits the dead level 1")
  local acc_sum = 0
  for i = 5, 24 do acc_sum = acc_sum + vals[i] end
  t.near(acc_sum / 20, 1.5, 0.6, "dither averages the wanted fractional level")
  t.ok(vals[1] ~= vals[2] or vals[3] ~= vals[4], "dither alternates between levels")
end
