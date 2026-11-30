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
    rings = { { map = "nope", offset = 100, span = 0, gain = 99 } },
    arc_level_1 = 500, arc_level_2 = -20,
    arc_color_1 = "chartreuse", arc_color_2 = "off",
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
  t.eq(s.arc_level_1, 127, "arc level clamped high")
  t.eq(s.arc_level_2, 0, "arc level clamped low")
  t.eq(s.arc_color_1, "white", "unknown colour name falls back to the default, not to off")
  t.eq(s.arc_color_2, "off", "off stays off")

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
  t.eq(back.arc_color_1, "white", "arc colour survived (default here)")
  t.eq(back.arc_level_1, 127, "arc level survived")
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
  t.eq(d.primary_row, 4, "arc 1 defaults to the bottom row")
  t.eq(d.row_dir, "up", "and the next arc goes up: rows read bottom to top as arcs 1..4")
  t.eq(d.idle_minutes, 0, "the keepalive never stops on its own by default")
  local cfg = c.sanitise(c.merge(d, { primary_row = 3, idle_minutes = 12 }), d)
  t.eq(cfg.primary_row, 3, "primary_row accepted")
  t.eq(cfg.idle_minutes, 12, "idle_minutes accepted")
  t.eq(c.sanitise(c.merge(d, { primary_row = 0 }), d).primary_row, 1, "primary_row 0 -> 1")
  t.eq(c.sanitise(c.merge(d, { primary_row = 99 }), d).primary_row, 4, "primary_row clamped to 4")
  t.eq(c.sanitise(c.merge(d, { primary_row = "x" }), d).primary_row, 4, "garbage -> default")
  t.eq(c.sanitise(c.merge(d, { row_dir = "down" }), d).row_dir, "down", "row_dir down")
  t.eq(c.sanitise(c.merge(d, { row_dir = "sideways" }), d).row_dir, "up", "garbage -> up")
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

  -- colours: one colour + one brightness per row, independent --------------------
  t.eq(d.arc_color_1, "white", "arc 1 white by default")
  t.eq(d.arc_color_4, "white", "arc 4 white by default")
  t.eq(d.arc_level_1, 127, "arc 1 knob LED at full brightness by default")
  t.eq(#c.palette_names >= 8, true, "the palette has something to choose from")
  for i = 1, #c.palette_names do
    local n = c.palette_names[i]
    t.ok(c.palette[n] ~= nil, "palette name " .. n .. " resolves")
    t.eq(#c.palette[n], 3, n .. " is an RGB triple")
  end
  t.ok(c.palette_names_off[#c.palette_names_off] == "off", "off is offered for the rows")
  t.eq(#c.palette_names_off, #c.palette_names + 1, "palette + off")

  -- every row can be a different colour, including off
  local rows = c.sanitise(c.merge(d, {
    arc_color_1 = "red", arc_color_2 = "blue", arc_color_3 = "off", arc_color_4 = "green",
  }), d)
  local t4 = c.rgb_table(rows)
  t.eq(t4[1][1][1], 127, "row 1 red: red channel")
  t.eq(t4[1][1][3], 0, "row 1 red: no blue")
  t.eq(t4[2][1][3], 127, "row 2 blue: blue channel")
  t.eq(t4[3][1][1] + t4[3][1][2] + t4[3][1][3], 0, "row 3 off: no light")
  t.eq(t4[4][1][2], 127, "row 4 green: green channel")
  t.eq(t4[1][1], t4[1][4], "a row is one colour")
  t.ok(t4[1][1] ~= t4[2][1], "neighbouring rows differ")

  -- per-row brightness is independent, and 0 silences that row's knob LEDs
  local lv = c.sanitise(c.merge(d, { arc_level_1 = 0, arc_level_2 = 40, arc_level_3 = 127 }), d)
  t.eq(c.level_for(lv, 1), 0, "row 1 knob LED off")
  t.eq(c.level_for(lv, 2), 40, "row 2 at 40")
  t.eq(c.level_for(lv, 3), 127, "row 3 full")

  -- an old v2 file (panel colour + global knob brightness) is carried over --------
  local f3 = io.open(TMP, "w")
  f3:write("return { version = 2, color = \"orange\", knob_led_level = 64, scale = 6 }\n")
  f3:close()
  local mig, foundm = c.load(TMP, d)
  t.eq(foundm, true, "a v2 file still loads")
  t.eq(mig.scale, 6, "its real settings are kept")
  t.eq(mig.arc_color_1, "orange", "the old panel colour becomes every row's colour")
  t.eq(mig.arc_color_4, "orange", "including the last row")
  t.eq(mig.arc_level_1, 64, "the old global brightness becomes every row's level")
  t.eq(mig.version, 3, "and the file is now version 3")
  os.remove(TMP)

  -- a version 1 file (before row_dir existed) gets the new row defaults ---
  local f2 = io.open(TMP, "w")
  f2:write("return { version = 1, primary_row = 1, scale = 5, rings = {} }\n")
  f2:close()
  local up, found = c.load(TMP, d)
  t.eq(found, true, "old file still loads")
  t.eq(up.scale, 5, "its real settings are kept")
  t.eq(up.primary_row, 4, "but the row defaults to the bottom, not to the old top")
  t.eq(up.row_dir, "up", "and the direction is the new default")
  t.eq(up.version, 3, "and the file is now version 3 when saved again")
  os.remove(TMP)
end
