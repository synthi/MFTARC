-- test/arc_frame_spec.lua -- exact norns arc semantics on the 64-cell buffer.

local af = require("arc_frame")

local function sum(f)
  local s = 0
  for i = 1, 64 do s = s + f[i] end
  return s
end

local TAU = math.pi * 2

return function()
  t.eq(af.N, 64, "64 LEDs")

  -- 1..64 with wrapping
  t.eq(af.index(1), 1, "index 1")
  t.eq(af.index(64), 64, "index 64")
  t.eq(af.index(0), 64, "index 0 wraps to 64")
  t.eq(af.index(65), 1, "index 65 wraps to 1")
  t.eq(af.index(-1), 63, "index -1 wraps to 63")
  t.eq(af.index(128), 64, "index 128 wraps to 64")

  local f = af.new()
  t.eq(sum(f), 0, "new buffer is dark")
  t.eq(af.any(f), false, "any() false on an empty frame")

  -- led
  af.led(f, 1, 15)
  t.eq(f[1], 15, "led 1 = 15")
  t.eq(af.any(f), true, "any() true when lit")
  af.led(f, 0, 7)
  t.eq(f[64], 7, "led 0 writes cell 64")
  af.led(f, 65, 3)
  t.eq(f[1], 3, "led 65 overwrites cell 1")
  af.led(f, 1, 99)
  t.eq(f[1], 15, "level clamped to 15")
  af.led(f, 1, -5)
  t.eq(f[1], 0, "negative level clamped to 0")

  -- relative
  af.all(f, 0)
  af.led(f, 2, 5)
  af.led(f, 2, 5, true)
  t.eq(f[2], 10, "relative adds")
  af.led(f, 2, 9, true)
  t.eq(f[2], 15, "relative clamps at 15")
  af.led(f, 2, 3)
  t.eq(f[2], 3, "absolute replaces")

  -- all
  af.all(f, 4)
  t.eq(sum(f), 64 * 4, "all(4)")
  af.all(f, 0)
  t.eq(sum(f), 0, "all(0) clears")

  -- segment: the full ring needs a value BELOW tau
  af.segment(f, 0, TAU, 8)
  t.eq(sum(f), 0, "segment(0, tau) lights nothing (tau wraps to 0)")
  af.segment(f, 0, 6.283, 8)
  t.eq(sum(f), 64 * 8, "segment(0, 6.283) lights the whole ring")
  af.segment(f, 0, TAU - 0.0001, 8)
  t.eq(sum(f), 64 * 8, "tau-0.0001 also fills the ring")
  af.all(f, 0)
  af.segment(f, 0, math.pi, 15)
  t.eq(sum(f), 32 * 15, "half the ring is half the cells")
  t.eq(f[32], 15, "last cell of the lit half")
  t.eq(f[33], 0, "first cell after it is dark")

  -- anti-aliasing: half a cell gets half the level
  af.all(f, 0)
  af.segment(f, 0, (TAU / 64) / 2, 15)
  t.eq(f[1], 8, "half covered -> round(7.5) = 8")
  t.eq(f[2], 0, "next cell untouched")
  af.all(f, 0)
  af.segment(f, 0, (TAU / 64) / 4, 15)
  t.eq(f[1], 4, "a quarter covered -> 4")

  -- wrap around north
  af.all(f, 0)
  af.segment(f, 6.0, 0.3, 15)
  t.eq(f[1], 15, "wrap: cell 1 lit")
  t.eq(f[3], 15, "wrap: cell 3 lit")
  t.eq(f[33], 0, "wrap: opposite side dark")
  t.eq(f[63], 15, "wrap: cell 63 lit")
  t.ok(f[62] > 0 and f[62] < 15, "wrap: partially covered cell is anti-aliased")

  -- zero length and level 0
  af.all(f, 15)
  af.segment(f, 2.0, 2.0, 15)
  t.eq(sum(f), 0, "from == to lights nothing")
  af.all(f, 15)
  af.segment(f, 0, math.pi, 0)
  t.eq(sum(f), 0, "level 0 erases")

  -- relative segments add on top of what was there
  af.all(f, 0)
  af.segment(f, 0, math.pi, 5)
  af.segment(f, 0, math.pi, 5, true)
  t.eq(f[1], 10, "relative segment accumulates")
  af.segment(f, 0, math.pi, 10, true)
  t.eq(f[1], 15, "relative segment clamps")

  -- backwards angles take the long way round, as in norns
  local function count_lit(g)
    local n = 0
    for i = 1, 64 do if g[i] > 0 then n = n + 1 end end
    return n
  end
  af.all(f, 0)
  af.segment(f, 0.5, -0.5, 15) -- -0.5 wraps to 5.78: 5.28 rad, the long way
  local long = count_lit(f)
  af.all(f, 0)
  af.segment(f, -0.5, 0.5, 15) -- 1.0 rad, the short way
  local short = count_lit(f)
  t.ok(long > 50 and long < 60, "b < a takes the long way round (" .. long .. " cells)")
  t.ok(short >= 9 and short <= 12, "a < b takes the short way (" .. short .. " cells)")

  -- intensity is accepted and ignored
  t.eq(af.intensity(1, 8), nil, "intensity is a no-op")
end
