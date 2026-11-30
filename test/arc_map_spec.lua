-- test/arc_map_spec.lua -- knob <-> arc/ring mapping and delta scaling.

local m = require("arc_map")

return function()
  -- 4 rows x 4 columns, row by row
  t.eq(m.row(0), 0, "knob 0 top row")
  t.eq(m.col(0), 0, "knob 0 first column")
  t.eq(m.arc(0), 1, "knob 0 -> arc 1")
  t.eq(m.ring(0), 1, "knob 0 -> ring 1")
  t.eq(m.arc(3), 1, "knob 3 still arc 1")
  t.eq(m.ring(3), 4, "knob 3 -> ring 4")
  t.eq(m.arc(4), 2, "knob 4 -> arc 2")
  t.eq(m.ring(4), 1, "knob 4 wraps to ring 1")
  t.eq(m.arc(15), 4, "knob 15 -> arc 4")
  t.eq(m.ring(15), 4, "knob 15 -> ring 4")

  local seen, ok_all = {}, true
  for i = 0, 15 do
    local key = m.arc(i) * 10 + m.ring(i)
    if seen[key] then ok_all = false end
    seen[key] = true
    if m.knob(m.row(i), m.col(i)) ~= i then ok_all = false end
  end
  t.ok(ok_all, "16 knobs map one to one, knob(row,col) inverts")

  -- delta scaling
  t.eq(m.scale_delta(0), 0, "zero delta")
  t.eq(m.scale_delta(1), 8, "one detent -> 8")
  t.eq(m.scale_delta(-1), -8, "one detent the other way")
  t.eq(m.scale_delta(2), 24, "two ticks -> 8*2*1.5")
  t.eq(m.scale_delta(2, { accel = false }), 16, "no acceleration -> 8*2")
  t.eq(m.scale_delta(-3), -48, "three ticks -> -(8*3*2)")
  t.eq(m.scale_delta(34), 1024, "fast spin is capped")
  t.eq(m.scale_delta(34, { max = 100 }), 100, "custom cap")
  t.eq(m.scale_delta(1, { scale = 0 }), 0, "scale 0 is allowed to be zero")
  t.eq(m.scale_delta(1, { scale = 1, accel = false }), 1, "scale 1")
  t.ok(m.scale_delta(-1) == -m.scale_delta(1), "symmetric")

  local ints = true
  for d = -34, 34 do
    local v = m.scale_delta(d)
    if v ~= math.floor(v) then ints = false end
    if d ~= 0 and v == 0 then ints = false end
    if d > 0 and v < 0 then ints = false end
    if d < 0 and v > 0 then ints = false end
  end
  t.ok(ints, "integer, non-zero, sign preserving over the whole range")

  -- velocity mode: value is already accelerated by the firmware
  t.eq(m.velocity_step(3), 3, "velocity passes small steps")
  t.eq(m.velocity_step(34), 34, "velocity keeps 34")
  t.eq(m.velocity_step(40, 34), 34, "velocity caps")
  t.eq(m.velocity_step(-40, 34), -34, "velocity caps negative")

  -- default ring output config
  local r = m.default_rings()
  t.eq(#r, 4, "four rings")
  t.eq(r[1].map, "compress", "default map")
  t.eq(r[4].seam, "south", "default seam")
  t.eq(r[2].gamma, 2.0, "default gamma")
end
