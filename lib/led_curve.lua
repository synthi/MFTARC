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
-- Every curve below keeps the same end points (0 -> 0, 1 -> 1) and is built on top of
-- the gamma mapping that is already in use, never on raw linear light. That is what
-- makes them comparable: pick one by ear/eye on the panel, not by spreadsheet.
local function shape_linear(v) return v end
local function shape_gamma(v, g) return v ^ g end
-- Exponential normalised to (e^(g*v) - 1) / (e^g - 1). g picks where it bends:
--   g < 2.2  -> brighter than gamma everywhere (gentler)
--   g > 2.2  -> darker than gamma everywhere (more contrast), g = 4 is the dark one
local function shape_exp(v, g)
  if g <= 1 then return v end
  local eg = math.exp(g)
  local ev = math.exp(g * v)
  if ev > eg then ev = eg end
  return (ev - 1) / (eg - 1)
end
-- Antilog of the same exponential: 1 - exp(1-v, g). Very bright even at small v, so most of
-- the ring is lit most of the time; the top end flattens out.
local function shape_antilog(v, g)
  return 1 - shape_exp(1 - v, g)
end
-- Inverse gamma: 1 - (1-v)^g. Bright at the bottom, flattens at the top (mirror of gamma).
local function shape_anti_gamma(v, g)
  return 1 - (1 - v) ^ g
end
-- Sigmoid in S: soft at both ends, steep in the middle.
local function shape_sigmoid(v) return v * v * (3 - 2 * v) end
-- Contrast: pushes the extremes away from 0.5, so a lit and an unlit side separate more.
--   g > 1  -> darker below 0.5 and brighter above it than linear
--   g = 1  -> linear
local function shape_contrast(v, g)
  local half = 0.5
  if v <= half then
    local x = v / half
    return half * x ^ g
  end
  local x = (1 - v) / half
  return 1 - half * x ^ g
end
-- Log: brightens the bottom, compresses the top more.
local function shape_log(v, k) return math.log(1 + k * v) / math.log(1 + k) end

-- Measured against gamma at v = 0.25 / 0.50 / 0.75 (level 0..127, floor 0, ceiling 127):
--   gamma            6 / 28 / 67     the default, tuned to the panel
--   exp hard         4 / 15 / 45     darker than gamma everywhere  (most contrast)
--   exp              12 / 32 / 67    a touch brighter than gamma in the middle
--   exp soft         19 / 45 / 80    clearly brighter than gamma
--   linear          32 / 64 / 95     flat: the top end looks compressed
--   antilog         60 / 95 / 115    almost everything lit, low end very bright
--   anti gamma      60 / 99 / 121    same idea, even flatter at the top
--   sigmoid         20 / 64 / 107    S: dark below half, steep through the middle
--   contrast        14 / 64 / 113    S with the extremes pushed further out
--   contrast soft   24 / 64 / 103    a gentler S than contrast
--   contrast hard    8 / 64 / 119    the most extreme S (dark low, bright high)
--   log             48 / 81 / 106    bright, mild
local SHAPES = {
  linear        = shape_linear,   -- light proportional to v
  gamma         = shape_gamma,    -- visually even steps (default, gamma 2.2)
  exp           = shape_exp,      -- exp with gamma's own exponent
  exp_soft      = function(v) return shape_exp(v, 1.2) end,
  exp_hard      = function(v) return shape_exp(v, 4.0) end,
  antilog       = shape_antilog,
  anti_gamma    = shape_anti_gamma,
  sigmoid       = shape_sigmoid,
  contrast      = shape_contrast,
  contrast_soft = function(v) return shape_contrast(v, 1.4) end,
  contrast_hard = function(v) return shape_contrast(v, 3.0) end,
  log           = shape_log,      -- reference
}

M.names = {}
for name in pairs(SHAPES) do M.names[#M.names + 1] = name end
table.sort(M.names)

-- Canonical curve name: "exp soft", "Exp  Soft" and "exp_soft" all become "exp_soft".
-- The menu shows names with spaces; the config file stores the canonical one. Nothing
-- else should have to care about the spelling.
function M.canon(name)
  if type(name) ~= "string" then return nil end
  local c = name:lower():gsub("%s+", "_")
  if SHAPES[c] then return c end
  return nil
end

M.SHAPES = SHAPES

M.defaults = {
  curve = "gamma",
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
  local f = SHAPES[M.canon(opts.curve or opts.shape or M.defaults.curve) or "gamma"]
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
