-- lib/arc_frame.lua
-- PURE. The 64-cell frame buffer of ONE virtual ring, with the exact semantics of the
-- norns arc device API (lua/core/arc.lua, quoted below) so that a script draws here what
-- it would draw on a real arc. The 64 -> 11 LED conversion happens later, in ring_render.
--
-- Documented conventions (monome docs, verified):
--   * 64 LEDs per ring, "sixteen-step brightness per LED" (0..15).
--   * OSC: "LED 0 is north. LED numbers increase clockwise."  norns is 1-based, so
--     LED 1 is north (norns study 4b: a:led(1,1,15) lights "the north-most LED").
--   * norns reference: positions are "numbers 1 through 64, with wrapping", segment
--     angles are "radians with wrapping".
--
-- Arc:segment is NOT "from here to there": it is an interval overlap per LED, with
-- `% tau` applied to all four arguments. Consequences that scripts depend on:
--   * segment(ring, 0, tau, v) lights NOTHING (tau % tau = 0), which is why scripts
--     write 6.283 / 6.283185 / tau-0.0001 / tau-0.1 for "the full ring".
--   * segment(ring, a, b) with b < a does not go backwards; it takes the long way
--     round (b is wrapped up into [0, tau)), so the lit arc is usually large.
--   * anti-aliasing: an LED covered for a fraction f of its width gets round(f*level).

local M = {}

M.N = 64
M.MAX = 15

local TAU = math.pi * 2
local SL = TAU / M.N -- radian width of one arc LED (5.625 deg)

local function round(x) return math.floor(x + 0.5) end

local function level_of(v)
  if not v or v ~= v then return 0 end
  if v < 0 then return 0 elseif v > M.MAX then return M.MAX end
  return math.floor(v)
end

function M.new()
  local f = {}
  for i = 1, M.N do f[i] = 0 end
  return f
end

-- norns LED positions are 1..64 with wrapping: 0 -> 64, 65 -> 1, -1 -> 63.
function M.index(i)
  return (math.floor(i) - 1) % M.N + 1
end

function M.led(f, i, level, rel)
  local k = M.index(i)
  local lv = level_of(level)
  if rel then
    lv = f[k] + lv
    if lv > M.MAX then lv = M.MAX end
  end
  f[k] = lv
  return k
end

function M.all(f, level, rel)
  local lv = level_of(level)
  for i = 1, M.N do
    if rel then
      local v = f[i] + lv
      f[i] = v > M.MAX and M.MAX or v
    else
      f[i] = lv
    end
  end
end

-- verbatim from lua/core/arc.lua
local function overlap(a, b, c, d)
  if a > b then
    return overlap(a, TAU, c, d) + overlap(0, b, c, d)
  elseif c > d then
    return overlap(a, b, c, TAU) + overlap(a, b, 0, d)
  else
    return math.max(0, math.min(b, d) - math.max(a, c))
  end
end

local function overlap_segments(a, b, c, d)
  a = a % TAU
  b = b % TAU
  c = c % TAU
  d = d % TAU
  return overlap(a, b, c, d)
end

-- Same loop as Arc:segment: every one of the 64 cells is written, zeros included.
function M.segment(f, from, to, level, rel)
  local lv = level or M.MAX
  for i = 1, M.N do
    local sa = SL * (i - 1)
    local sb = SL * i
    local o = overlap_segments(from, to, sa, sb)
    local val = round(o / SL * lv)
    if rel then
      local v = f[i] + val
      f[i] = v > M.MAX and M.MAX or v
    else
      f[i] = val
    end
  end
end

-- Arc:intensity exists in norns but no script in the 30-script survey uses it.
-- Kept so a call from an unknown script cannot break the device.
function M.intensity() end

-- true if any cell differs (used by the mod to skip empty frames)
function M.any(f)
  for i = 1, M.N do
    if f[i] > 0 then return true end
  end
  return false
end

return M
