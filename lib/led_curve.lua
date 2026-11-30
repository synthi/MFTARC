-- lib/led_curve.lua
-- PURE. Level <-> light mapping for the MFT ring LEDs.
--
-- Hardware facts this module is built on (firmware + probes, docs/probe-results.md):
--   * PWM has NUM_OF_FRAMES = 80 steps (DMA_BUFFER_SIZE 2560 / DMA_FRAME_SIZE 32).
--   * set_indicator_levels() does  lv = level*80 >> 7, so
--         duty(level) = floor(level*80/128) / 80
--     i.e. the duty is LINEAR in `level`, with integer truncation.
--   * Consequence 1: level 1 truncates to 0 -> the LED is OFF. The first visible
--     level is 2, and it is already 1/80 = 1.25% duty ~ 14% perceived brightness.
--     There is nothing between "off" and "14%": that is the real hardware floor.
--   * Consequence 2: perceived brightness is not linear in level. With the usual
--     eye gamma 2.2, perceived = duty^(1/2.2):
--         level  2 -> 14%   level 16 -> 39%   level 40 -> 59%
--         level 64 -> 73%   level 96 -> 88%   level 127 -> 99%
--     so level 40 (31% duty) *looks* like 59%, and the top 30 levels only buy 11%.
--
-- Therefore anything that wants visually even steps must apply the INVERSE of the
-- eye curve: level ~ v^2.2 with v = wanted brightness 0..1. That is shape "gamma",
-- the default here and the meaning of `gamma` in lib/ring_render.lua.
--
-- `floor` and `ceiling` do not clamp the input: they RESCALE the output range, so
-- the whole visible range stays usable inside a narrower window
-- (out = floor + (ceiling-floor) * shape(v)). v = 0 still means "off", never floor.

local M = {}

M.MAX = 127
M.STEPS = 80          -- real PWM steps (NUM_OF_FRAMES)
M.FIRST_VISIBLE = 2   -- smallest level with a non-zero duty
M.EYE_GAMMA = 2.2

-- Duty (0..1) that the firmware actually applies for a level 0..127.
function M.duty(level)
  if level ~= level then return 0 end -- NaN
  if level < 0 then level = 0 elseif level > M.MAX then level = M.MAX end
  return math.floor(level * M.STEPS / 128) / M.STEPS
end

-- Perceived brightness 0..1 of a level, with the eye curve folded in.
function M.perceived(level)
  local d = M.duty(level)
  if d <= 0 then return 0 end
  return d ^ (1 / M.EYE_GAMMA)
end

-- Shape functions take plain numbers (v, gamma, knee): no table is allocated per call,
-- which matters because level() runs 11 times per ring per output tick.
local function shape_linear(v) return v end
local function shape_gamma(v, g) return v ^ g end
local function shape_sigmoid(v) return v * v * (3 - 2 * v) end
local function shape_log(v, k) return math.log(1 + k * v) / math.log(1 + k) end

local SHAPES = {
  linear = shape_linear,   -- light proportional to v: top end looks compressed
  gamma = shape_gamma,     -- visually even steps (default, gamma 2.2)
  sigmoid = shape_sigmoid, -- soft at both ends, but 10% dead at each end
  log = shape_log,         -- brightens the bottom, compresses the top more
}

M.names = {}
for name in pairs(SHAPES) do M.names[#M.names + 1] = name end
table.sort(M.names)

M.defaults = {
  shape = "gamma",
  gamma = M.EYE_GAMMA,
  knee = 9,
  floor = 0,
  ceiling = M.MAX,
}

-- v 0..1 (wanted brightness) -> LED level as a FLOAT, 0..127, unrounded and with no
-- first-visible raise. Only the dither path needs this: it diffuses the fractional part
-- across ticks so a wanted 1.4 can show as 0,2,2,2,0,2...
function M.level_f(v, opts)
  opts = opts or M.defaults
  if v ~= v then return 0 end -- NaN
  if v <= 0 then return 0 end
  if v > 1 then v = 1 end
  local f = SHAPES[opts.shape or M.defaults.shape] or shape_gamma
  local lo = opts.floor or M.defaults.floor
  local hi = opts.ceiling or M.defaults.ceiling
  if lo < 0 then lo = 0 elseif lo > M.MAX then lo = M.MAX end
  if hi < lo then hi = lo elseif hi > M.MAX then hi = M.MAX end
  local s = f(v, opts.gamma or M.defaults.gamma, opts.knee or M.defaults.knee)
  if s < 0 then s = 0 elseif s > 1 then s = 1 end
  local lv = lo + (hi - lo) * s
  if lv > M.MAX then lv = M.MAX end
  return lv
end

-- v 0..1 (wanted brightness) -> LED level 0..127.
-- v = 0 always returns 0 (off). ANY non-zero v returns at least FIRST_VISIBLE: with the
-- gamma mapping an arc cell at level 1..3 produces ~0.004 of light, which would round to
-- 0 and vanish. Level 1 is physically dark, so the floor of the whole chain is level 2
-- (1.25% duty, ~14% perceived) and nothing dimmer is possible.
function M.level(v, opts)
  if not v or v ~= v or v <= 0 then return 0 end
  local lv = math.floor(M.level_f(v, opts) + 0.5)
  local lo = M.FIRST_VISIBLE
  local f = opts and opts.floor
  if f and f > lo then lo = f end
  if lv < lo then lv = lo end
  if lv > M.MAX then lv = M.MAX end
  return lv
end

-- Level whose perceived brightness is p (0..1). Used for marker/moving levels.
function M.from_perceived(p)
  if p ~= p or p <= 0 then return 0 end
  if p >= 1 then return M.MAX end
  local lv = math.ceil(p ^ M.EYE_GAMMA * 128)
  if lv < M.FIRST_VISIBLE then lv = M.FIRST_VISIBLE end
  if lv > M.MAX then lv = M.MAX end
  return lv
end

-- Two levels in the same PWM step are identical on screen. Collapse to the first
-- level of the step so out_queue can drop messages that change nothing.
function M.quantise(level)
  local d = M.duty(level)
  if d <= 0 then return 0 end
  local lv = math.ceil(d * 128)
  if lv < M.FIRST_VISIBLE then lv = M.FIRST_VISIBLE end
  if lv > M.MAX then lv = M.MAX end
  return lv
end

-- Precomputed lookup table: table[n] = level for v = n/N, table[0] for v = 0.
function M.table(n, opts)
  local out = {}
  for i = 0, n do out[i] = M.level(i / n, opts) end
  return out
end

return M
