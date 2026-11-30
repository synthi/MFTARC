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

  -- row <-> arc rotation (cfg.primary_row) --------------------------------
  -- identity with primary_row = 1
  for d = 1, 4 do t.eq(m.row_for_arc(1, d), d, "primary 1: arc " .. d .. " on row " .. d) end
  for row = 1, 4 do t.eq(m.arc_for_row(1, row), row, "primary 1: row " .. row .. " is arc " .. row) end
  -- arc 1 draws on the chosen row and the rest follow it, wrapping
  t.eq(m.row_for_arc(3, 1), 3, "primary 3: arc 1 on row 3")
  t.eq(m.row_for_arc(3, 2), 4, "primary 3: arc 2 on row 4")
  t.eq(m.row_for_arc(3, 3), 1, "primary 3: arc 3 wraps to row 1")
  t.eq(m.row_for_arc(3, 4), 2, "primary 3: arc 4 on row 2")
  -- and the inverse
  for p = 1, 4 do
    for row = 1, 4 do
      local d = m.arc_for_row(p, row)
      t.eq(m.row_for_arc(p, d), row, "primary " .. p .. ": row " .. row .. " round trips")
    end
  end
  -- all 16 knobs, primary 2: knob 1..4 (row 1) belong to arc 4
  t.eq(select(1, m.arc_ring(2, 0)), 4, "primary 2: knob 1 is arc 4")
  t.eq(select(2, m.arc_ring(2, 0)), 1, "primary 2: knob 1 is ring 1")
  t.eq(select(1, m.arc_ring(2, 4)), 1, "primary 2: knob 5 (row 2) is arc 1")
  t.eq(select(1, m.arc_ring(2, 15)), 3, "primary 2: knob 16 (row 4) is arc 3")
  t.eq(select(2, m.arc_ring(2, 15)), 4, "primary 2: knob 16 is ring 4")
  -- every knob maps to exactly one (arc, ring) and every pair is hit once
  for p = 1, 4 do
    local seen = {}
    for i = 0, 15 do
      local d, r = m.arc_ring(p, i)
      local key = d * 10 + r
      t.ok(not seen[key], "primary " .. p .. ": knob " .. i .. " mapping is unique")
      seen[key] = true
    end
    for d = 1, 4 do
      for r = 1, 4 do
        t.ok(seen[d * 10 + r], "primary " .. p .. ": arc " .. d .. " ring " .. r .. " has a knob")
      end
    end
  end
  -- direction: the shipped default is arc 1 at the bottom, going up ----------
  -- rows 1..4 are top to bottom, so "up" is -1
  t.eq(m.dir_value("up"), -1, "the config word 'up' is -1")
  t.eq(m.dir_value("down"), 1, "and 'down' is +1")
  t.eq(m.dir_value(nil), 1, "no direction means down, for the old two-argument calls")
  t.eq(m.row_for_arc(4, 1, -1), 4, "default: arc 1 on the bottom row")
  t.eq(m.row_for_arc(4, 2, -1), 3, "arc 2 right above it")
  t.eq(m.row_for_arc(4, 3, -1), 2, "arc 3 above that")
  t.eq(m.row_for_arc(4, 4, -1), 1, "arc 4 on the top row, no jump anywhere")
  for row = 1, 4 do
    local d = m.arc_for_row(4, row, -1)
    t.eq(m.row_for_arc(4, d, -1), row, "default: row " .. row .. " round trips")
  end
  -- the inverse works in both directions, for every anchor
  for p = 1, 4 do
    for _, dir in ipairs({ 1, -1 }) do
      for row = 1, 4 do
        local d = m.arc_for_row(p, row, dir)
        t.eq(m.row_for_arc(p, d, dir), row, "p" .. p .. " dir" .. dir .. ": row " .. row .. " round trips")
      end
    end
  end
  -- bottom-left knob (index 12) is arc 1 ring 1 with the default rows
  t.eq(select(1, m.arc_ring(4, 12, -1)), 1, "default: knob 13 is arc 1")
  t.eq(select(2, m.arc_ring(4, 12, -1)), 1, "default: knob 13 is ring 1")
  t.eq(select(1, m.arc_ring(4, 0, -1)), 4, "default: knob 1 (top left) is arc 4")

  -- every mapping result is an INTEGER. It used to be 4.0 (row() divided with /), and
  -- "arc_level_" .. 4.0 is "arc_level_4.0", a key that never exists: that silently broke
  -- both the per-row colour and the per-row brightness lookups.
  for i = 0, 15 do
    local d, r = m.arc_ring(4, i, -1)
    t.eq(math.type(d), "integer", "knob " .. (i + 1) .. ": arc is an integer")
    t.eq(math.type(r), "integer", "knob " .. (i + 1) .. ": ring is an integer")
  end
  t.eq(math.type(m.row(5)), "integer", "row() is an integer")


  -- default ring output config
  local r = m.default_rings()
  t.eq(#r, 4, "four rings")
  t.eq(r[1].map, "compress", "default map")
  t.eq(r[4].seam, "south", "default seam")
  t.eq(r[2].gamma, 2.0, "default gamma")
end
