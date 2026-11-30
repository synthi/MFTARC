-- test/config_spec.lua -- defaults, merge, sanitise, save/load round trip.

local c = require("config")

local TMP = "/tmp/mft_arc_test.conf"
local MISSING = "/tmp/mft_arc_test_missing.conf"

return function()
  local d = c.defaults
  t.eq(d.out_mode, "frames", "default output mode uses the patched firmware")
  t.eq(#d.rings, 4, "four rings")
  t.eq(d.rings[1].map, "compress", "default map")
  t.eq(d.marker_level, 127, "marker at full brightness")
  t.eq(d.moving_level, 78, "moving peak 1.25x dimmer")

  -- path join
  t.eq(c.path("/home/x/dust/data"), "/home/x/dust/data/" .. c.FILENAME, "path join")
  t.eq(c.path("/home/x/dust/data/"), "/home/x/dust/data/" .. c.FILENAME, "trailing slash")
  t.eq(c.path(""), c.FILENAME, "no dir -> bare filename")

  -- merge fills the gaps and keeps the loaded values
  local m = c.merge(d, { scale = 3, rings = { { map = "crop" } } })
  t.eq(m.scale, 3, "loaded value wins")
  t.eq(m.accel, d.accel, "missing key comes from the defaults")
  t.eq(m.rings[1].map, "crop", "nested override")
  t.eq(m.rings[1].seam, "south", "nested default kept")
  t.eq(#m.rings, 4, "defaults fill the ring list")
  t.eq(d.scale, 8, "defaults were not mutated")

  -- sanitise clamps everything the mod relies on
  local s = c.sanitise(c.merge(d, {
    scale = 999, budget = 0, rate_hz = 5000, ema = 2,
    floor = 90, ceiling = 60, moving_level = 300,
    out_mode = "bogus", accel = "yes",
    rings = { { map = "nope", offset = 100, span = 0, gain = 99, rgb = { 300, -5, 50 } } },
  }))
  t.eq(s.scale, 64, "scale clamped")
  t.eq(s.budget, 1, "budget at least 1")
  t.eq(s.rate_hz, 400, "rate clamped")
  t.eq(s.ema, 1, "ema clamped")
  t.eq(s.ceiling, 90, "ceiling pushed up to the floor")
  t.eq(s.moving_level, 90, "moving level capped by the ceiling")
  t.eq(s.out_mode, "frames", "bad out_mode falls back")
  t.eq(s.accel, true, "non boolean falls back")
  t.eq(s.rings[1].map, "compress", "unknown map falls back")
  t.eq(s.rings[1].offset, 63, "offset clamped")
  t.eq(s.rings[1].span, 1, "span clamped to at least 1")
  t.eq(s.rings[1].gain, 8, "gain clamped")
  t.eq(s.rings[1].rgb[1], 127, "rgb clamped high")
  t.eq(s.rings[1].rgb[2], 0, "rgb clamped low")
  t.eq(s.rings[1].rgb[3], 50, "rgb kept")

  local s2 = c.sanitise(c.merge(d, { rings = { {}, {}, {}, {}, {}, {} } }))
  t.eq(#s2.rings, 4, "extra rings trimmed")

  -- round trip through a real file
  local cfg = c.merge(d, { scale = 12, rings = { { map = "fit", seam = 90 } } })
  local ok = c.save(TMP, cfg)
  t.eq(ok, true, "save returns true")
  local back, found = c.load(TMP, d)
  t.eq(found, true, "load reports the file")
  t.eq(back.scale, 12, "scale survived the round trip")
  t.eq(back.rings[1].map, "fit", "nested map survived")
  t.eq(back.rings[1].seam, 90, "numeric seam survived")
  t.eq(back.rings[1].rgb[1], 127, "rgb survived")
  t.eq(back.marker_level, d.marker_level, "defaults fill the rest")
  os.remove(TMP)

  -- missing and broken files fall back to the defaults
  local miss, found2 = c.load(MISSING, d)
  t.eq(found2, false, "missing file reported")
  t.eq(miss.scale, d.scale, "missing file -> defaults")

  local f = io.open(TMP, "w")
  f:write("return { this is not lua ")
  f:close()
  local broken, found3 = c.load(TMP, d)
  t.eq(found3, false, "broken file reported")
  t.eq(broken.budget, d.budget, "broken file -> defaults")
  os.remove(TMP)

  -- a file that evaluates but is not a table
  f = io.open(TMP, "w")
  f:write("return 42\n")
  f:close()
  local weird, found4 = c.load(TMP, d)
  t.eq(found4, false, "non table reported")
  t.eq(weird.scale, d.scale, "non table -> defaults")
  os.remove(TMP)

  -- the file has no access to globals
  f = io.open(TMP, "w")
  f:write("return { out_mode = tostring(1) }\n")
  f:close()
  local sandboxed, found5 = c.load(TMP, d)
  t.eq(found5, false, "global access makes the chunk fail")
  t.eq(sandboxed.out_mode, "frames", "and we get the defaults")
  os.remove(TMP)

  t.eq(type(c.encode(d)), "string", "encoder returns text")

  -- lifecycle fields ------------------------------------------------------
  t.eq(d.primary_row, 1, "primary_row defaults to the top row")
  t.eq(d.idle_minutes, 0, "the keepalive never stops on its own by default")
  local cfg = c.sanitise(c.merge(d, { primary_row = 3, idle_minutes = 12 }), d)
  t.eq(cfg.primary_row, 3, "primary_row accepted")
  t.eq(cfg.idle_minutes, 12, "idle_minutes accepted")
  t.eq(c.sanitise(c.merge(d, { primary_row = 0 }), d).primary_row, 1, "primary_row 0 -> 1")
  t.eq(c.sanitise(c.merge(d, { primary_row = 99 }), d).primary_row, 4, "primary_row clamped to 4")
  t.eq(c.sanitise(c.merge(d, { primary_row = "x" }), d).primary_row, 1, "garbage -> default")
  t.eq(c.sanitise(c.merge(d, { idle_minutes = -5 }), d).idle_minutes, 0, "negative idle -> 0")
  t.eq(c.sanitise(c.merge(d, { idle_minutes = 1e9 }), d).idle_minutes, 1440, "idle capped at a day")
  t.eq(c.sanitise(c.merge(d, { idle_minutes = 2.7 }), d).idle_minutes, 2, "idle is whole minutes")
  -- and both survive a save/load round trip
  f = io.open(TMP, "w"); f:close()
  c.save(TMP, c.sanitise(c.merge(d, { primary_row = 4, idle_minutes = 7 }), d))
  local rt = c.load(TMP, d)
  t.eq(rt.primary_row, 4, "primary_row survives save/load")
  t.eq(rt.idle_minutes, 7, "idle_minutes survives save/load")
  os.remove(TMP)
end
