-- lib/ring_render.lua
-- PURE. 64 arc cell levels (0..15) -> the 11 ring LED levels (0..127) + wedge.
--
-- Spec: BRIEF_FIRMWARE.md, phase F2. Geometry measured on the unit in probe p15:
--   led_angles[k] = -135 + 27*(k-1) degrees clockwise from 12 o'clock, k = 1..11
--   LED 1 = 7:30, LED 6 = 12:00, LED 11 = 4:30, 90 degree gap at the bottom.
--   Arc cell i (1..64) is centred at theta_i = (i-0.5)*360/64 clockwise from north.
--
-- Chain per output tick: theta -> phi (map) -> linear light (gamma) -> energy
-- conserving splat on the two neighbouring LEDs -> level through lib/led_curve
-- (which owns the hardware duty curve and the floor/ceiling window).
--
-- No allocations after the first call: pass a state table (st) to reuse acc/out.

local curve = require("led_curve")

local M = {}

M.N_CELLS = 64
M.N_LEDS = 11
M.DEFAULT_ANGLES = { -135, -108, -81, -54, -27, 0, 27, 54, 81, 108, 135 }

-- The end LEDs of the span lose half their angular band to the gap, so light landing on
-- them is scaled by 2. See the comment in splat().
M.default_end_gain = 2

local SEAMS = { south = 180, north = 0 }

-- Kernel for splitting one arc cell between the two neighbouring LEDs.
-- linear: weight proportional to angular distance (light is conserved, sharp).
-- cosine: w = 0.5*(1-cos(pi*t)), softer at the cell edges, same total.
local KERNELS = {
  linear = function(t) return t end,
  cosine = function(t) return 0.5 * (1 - math.cos(math.pi * t)) end,
}
M.kernel_names = { "linear", "cosine" }

-- Weight that goes to the SECOND of the two LEDs for an interpolation factor t (0..1).
function M.kernel_weight(t, name)
  local k = KERNELS[name or "linear"] or KERNELS.linear
  return k(t)
end


function M.seam_deg(seam)
  if type(seam) == "number" then return seam end
  local d = seam and SEAMS[seam]
  if not d then d = 180 end
  return d
end

-- degrees wrapped into (-180, 180]
local function wrap180(d)
  d = d % 360
  if d > 180 then d = d - 360 end
  return d
end

-- Fills acc[1..n] with linear light. Returns the wedge value (0..1+).
-- cfg: { map = compress|crop|fit, seam = south|north|degrees, fit = {ta, tb},
--        gamma = 2.0, gap_policy = split|drop, led_angles = {...} }
function M.splat(frame, cfg, acc)
  cfg = cfg or {}
  local angles = cfg.led_angles or M.DEFAULT_ANGLES
  local n = #angles
  for k = 1, n do acc[k] = 0 end
  local map = cfg.map or "compress"
  local gap = cfg.gap_policy or "split"
  local gamma = cfg.gamma or 2.0
  local seam = M.seam_deg(cfg.seam)
  local fit = cfg.fit
  local a_lo, a_hi = angles[1], angles[n]
  local end_gain = cfg.end_gain
  if end_gain == nil then end_gain = M.default_end_gain end
  local kern = KERNELS[cfg.kernel or "linear"] or KERNELS.linear
  local wedge = 0

  for i = 1, M.N_CELLS do
    local v = frame[i] or 0
    if v > 0 then
      local light = (v / 15) ^ gamma
      -- rotate so that `seam` lands in the bottom gap (seam south = no rotation)
      local theta = wrap180((i - 0.5) * 360 / M.N_CELLS - seam + 180)
      local phi, dropped = theta, false
      if map == "compress" then
        phi = 0.75 * theta
      elseif map == "fit" and fit and fit[2] > fit[1] then
        if theta >= fit[1] and theta <= fit[2] then
          phi = a_lo + (theta - fit[1]) / (fit[2] - fit[1]) * (a_hi - a_lo)
        else
          dropped = true
        end
      end
      if not dropped then
        if phi < a_lo or phi > a_hi then
          if map == "crop" then
            wedge = wedge + light -- south wedge feeds the bottom RGB pixel
          elseif gap == "drop" then
            -- nothing
          else
            -- split between the two end LEDs by angular proximity
            local d1 = math.abs(phi - a_lo)
            local d2 = math.abs(phi - a_hi)
            local w = d1 / (d1 + d2)
            acc[1] = acc[1] + light * (1 - w)
            acc[n] = acc[n] + light * w
          end
        elseif phi <= a_lo then
          acc[1] = acc[1] + light
        elseif phi >= a_hi then
          acc[n] = acc[n] + light
        else
          local k = 1
          while k < n - 1 and phi > angles[k + 1] do k = k + 1 end
          local span = angles[k + 1] - angles[k]
          local tpos = (phi - angles[k]) / span
          if tpos < 0 then tpos = 0 elseif tpos > 1 then tpos = 1 end
          local w2 = kern(tpos)
          acc[k] = acc[k] + light * (1 - w2)
          acc[k + 1] = acc[k + 1] + light * w2
        end
      end
    end
  end

  -- The two LEDs at the ends of the span only see half of their angular band: the other
  -- half falls outside [a_lo, a_hi] (the 90 deg gap at the bottom, or the edge of a fitted
  -- window). Without this, a uniform ring renders as 32 32 ... 32 16 with half-bright ends
  -- (measured: gemini ring 4 / marcovaldo full-ring fills). Content near the gap edges is
  -- compensated; the rest of the ring is untouched because each cell only reaches 1-2 LEDs.
  if end_gain ~= 1 and n >= 3 then
    acc[1] = acc[1] * end_gain
    acc[n] = acc[n] * end_gain
  end
  return wedge
end

-- Angular smear of the light field. Lengths are ALWAYS in degrees, never in LED
-- counts, so the look does not change if the geometry or the LED count changes.
--   cfg.blur_deg  symmetric widening (gaussian sigma, degrees)
--   cfg.tail_deg  comet trail behind a moving peak (one sided, degrees)
--   cfg.comet_dir which way the trail falls: -1 = counter-clockwise (trails a
--                 clockwise motion), +1 = clockwise. Default -1.
-- Lights are normalised after the symmetric blur so a uniform ring stays uniform;
-- the tail is NOT normalised (a deliberate comet, slightly brighter than the dot).
function M.smear(light, cfg, st)
  local tail = cfg.tail_deg or 0
  local sigma = cfg.blur_deg or 0
  if tail <= 0 and sigma <= 0 then return light end
  local angles = cfg.led_angles or M.DEFAULT_ANGLES
  local n = #angles
  local tmp = st.smear or {}
  st.smear = tmp

  if tail > 0 then
    local dir = cfg.comet_dir or -1
    local tau_deg = tail / 3 -- ~95% of the trail inside tail_deg
    for k = 1, n do
      local sum = 0
      for j = 1, n do
        local d = (angles[k] - angles[j]) * dir
        if d >= 0 then sum = sum + light[j] * math.exp(-d / tau_deg) end
      end
      tmp[k] = sum
    end
    for k = 1, n do light[k] = tmp[k] end
  end

  if sigma > 0 then
    local s2 = 2 * sigma * sigma
    for k = 1, n do
      local sum, wsum = 0, 0
      for j = 1, n do
        local d = angles[j] - angles[k]
        local w = math.exp(-(d * d) / s2)
        sum = sum + light[j] * w
        wsum = wsum + w
      end
      tmp[k] = sum / wsum
    end
    for k = 1, n do light[k] = tmp[k] end
  end
  return light
end

-- a = 1 - exp(-dt/tau) : independent of the tick rate, unlike a per-tick alpha.
local function alpha_for(dt, tau_ms)
  if not tau_ms or tau_ms <= 0 then return nil end
  return 1 - math.exp(-dt / (tau_ms * 0.001))
end

-- Full tick. Returns out[1..11] (levels 0..127) plus out.wedge and out.recomputed.
-- cfg: map/seam/fit/gap_policy/led_angles/end_gain/gamma/kernel (splat)
--      tail_deg/blur_deg/comet_dir (smear)
--      floor/ceiling/gain/ema (led_curve)
--      tau_attack/tau_release (ms) + dt (s), dither (bool)
function M.render(frame, cfg, st)
  cfg = cfg or {}
  st = st or {}
  local acc = st.acc
  if not acc then acc = {}; st.acc = acc end
  local out = st.out
  if not out then out = {}; st.out = out end
  local n = #(cfg.led_angles or M.DEFAULT_ANGLES)

  -- A frame identical to the previous one that has finished smoothing needs no work:
  -- scripts redraw on every encoder turn with the same values more often than not.
  -- Dithering is excluded: it must keep alternating even when the frame repeats.
  local last = st.last
  if not last then last = {}; st.last = last end
  local same = st.seen == true and st.settled == true and not cfg.dither
  if same then
    for i = 1, M.N_CELLS do
      if (frame[i] or 0) ~= last[i] then same = false; break end
    end
  end
  if same then
    out.recomputed = false
    return out, out.wedge
  end
  st.seen = true
  for i = 1, M.N_CELLS do last[i] = frame[i] or 0 end

  local wedge = M.splat(frame, cfg, acc)
  M.smear(acc, cfg, st)

  local lopts = st.lopts
  if not lopts then lopts = {}; st.lopts = lopts end
  lopts.curve = cfg.curve or "gamma"
  lopts.floor = cfg.floor or 0
  lopts.ceiling = cfg.ceiling or curve.MAX

  local gain = cfg.gain or 1.0
  local prev = st.prev
  local a_up = alpha_for(cfg.dt or (1 / 60), cfg.tau_attack)
  local a_dn = alpha_for(cfg.dt or (1 / 60), cfg.tau_release)
  local alpha = cfg.ema
  if (a_up or a_dn) and not prev then
    prev = {}
    st.prev = prev
    st.settled = false
  end

  -- legacy per-tick alpha on the OUTPUT LEVEL (kept so old configs and tests work;
  -- the time based attack/release above is the preferred path)
  local eprev = nil
  if not prev and alpha and alpha > 0 then
    eprev = st.ema_prev
    if not eprev then eprev = {}; st.ema_prev = eprev end
  end

  local dith = nil
  if cfg.dither then
    dith = st.dither
    if not dith then dith = {}; st.dither = dith end
  end

  local settling = false
  for k = 1, n do
    local target = gain * acc[k]
    if prev then
      local cur = prev[k]
      if cur == nil then cur = 0; prev[k] = 0 end
      local diff = target - cur
      if diff > 1e-4 or diff < -1e-4 then
        local a = (diff > 0) and (a_up or 1) or (a_dn or 1)
        cur = cur + a * diff
        prev[k] = cur
        settling = true
      else
        cur = target
        prev[k] = target
      end
      target = cur
    end
    local lv = curve.level(target, lopts)
    if eprev then
      local old = eprev[k] or 0
      local nl = math.floor(old + alpha * (lv - old) + 0.5)
      if nl ~= old then settling = true end -- not settled while the ema is still moving
      eprev[k] = nl
      lv = nl
    end
    if dith then
      -- temporal error diffusion: the PWM has 80 steps but level 1 is dead, so a
      -- fractional level is shown by alternating 0 and 2 across ticks
      local want = curve.level_f(target, lopts)
      local v = want + (dith[k] or 0)
      lv = math.floor(v + 0.5)
      if lv < 0 then lv = 0 elseif lv > curve.MAX then lv = curve.MAX end
      if lv == 1 then lv = 0 end -- level 1 is physically dark
      dith[k] = v - lv
      if dith[k] > 1 then dith[k] = 1 elseif dith[k] < -1 then dith[k] = -1 end
    end
    out[k] = lv
  end
  st.settled = not settling
  if wedge > 1 then wedge = 1 elseif wedge < 0 then wedge = 0 end
  out.wedge = wedge
  out.recomputed = true
  return out, wedge
end

-- Convenience for menus/tests: level for a static "marker" or a moving peak.
function M.marker_level(opts) return curve.level(1.0, opts) end
function M.moving_level(ratio, ceiling)
  -- ratio = how much dimmer the moving peak must look than a marker (1.25 works)
  return curve.from_perceived(curve.perceived(ceiling or curve.MAX) / (ratio or 1.25))
end

return M
