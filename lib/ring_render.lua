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
          acc[k] = acc[k] + light * (1 - tpos)
          acc[k + 1] = acc[k + 1] + light * tpos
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

-- Full tick. Returns out[1..11] (levels 0..127) plus out.wedge (0..1) and wedge.
-- cfg adds: gain (1.0), floor/ceiling (levels 0/127), ema (nil or alpha 0..1).
function M.render(frame, cfg, st)
  cfg = cfg or {}
  st = st or {}
  local acc = st.acc
  if not acc then acc = {}; st.acc = acc end
  local out = st.out
  if not out then out = {}; st.out = out end

  local wedge = M.splat(frame, cfg, acc)

  local lopts = st.lopts
  if not lopts then lopts = { shape = "linear" }; st.lopts = lopts end
  lopts.floor = cfg.floor or 0
  lopts.ceiling = cfg.ceiling or curve.MAX

  local gain = cfg.gain or 1.0
  local alpha = cfg.ema
  local prev
  if alpha then
    prev = st.prev
    if not prev then prev = {}; st.prev = prev end
  end

  local n = #acc
  for k = 1, n do
    local lv = curve.level(gain * acc[k], lopts)
    if prev then
      local old = prev[k] or 0
      lv = math.floor(old + alpha * (lv - old) + 0.5)
      prev[k] = lv
    end
    out[k] = lv
  end
  if wedge > 1 then wedge = 1 elseif wedge < 0 then wedge = 0 end
  out.wedge = wedge
  return out, wedge
end

-- Convenience for menus/tests: level for a static "marker" or a moving peak.
function M.marker_level(opts) return curve.level(1.0, opts) end
function M.moving_level(ratio, ceiling)
  -- ratio = how much dimmer the moving peak must look than a marker (1.25 works)
  return curve.from_perceived(curve.perceived(ceiling or curve.MAX) / (ratio or 1.25))
end

return M
