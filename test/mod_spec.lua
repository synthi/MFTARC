-- test/mod_spec.lua -- mod.lua against a faithful fake of norns' arc/midi dispatch.

local fake = require("fake_norns")
local mod = require("mod")
local mft = require("mft_proto")
local af = require("arc_frame")

local function new_env()
  local env = fake.new()
  local t = { now = 0 }
  env.now = function() return t.now end
  env.advance = function(d) t.now = t.now + d end
  return env
end

local function init(env, over)
  local opts = { arc = env.arc, midi = env.midi, norns = env.norns, now = env.now,
                 globals = {}, log = function() end }
  for k, v in pairs(over or {}) do opts[k] = v end
  return mod.init(opts)
end

-- The routing tests are about knob -> (arc, ring), not about where arc 1 sits today, so
-- they pin the rows to "arc 1 on top, going down": knob 1 is arc 1 ring 1, knob 5 is arc 2
-- ring 1, and knob numbers stay readable. The default (arc 1 at the bottom, going up) has
-- its own test further down, and the menu can change either value.
local function pin_rows(st)
  local cfg = require("config")
  mod.set_config(st, cfg.merge(st.cfg, { primary_row = 1, row_dir = "down" }))
  return st
end

-- Walk the SysEx blocks of every message sent so far and count the messages whose ring
-- blocks are all zero (a "black" frame). Block sizes: 00/01/02 are 5 bytes, 03 is 13.
local function count_blacks(env, from)
  local n = 0
  for i = from or 1, #env.sent do
    local b = env.sent[i].bytes
    local pos = 7 -- 5 header + config sub
    local seen, allzero = 0, true
    while pos <= #b - 1 do
      local sub = b[pos]
      if sub == mft.RING_SUB then
        seen = seen + 1
        for k = pos + 2, pos + 12 do
          if b[k] ~= nil and b[k] ~= 0 then allzero = false end
        end
        pos = pos + 13
      else
        pos = pos + 5
      end
    end
    if seen > 0 and allzero then n = n + 1 end
  end
  return n
end

local function lit(st, d, r)
  local n = 0
  local f = st.slots[d][r].frame
  for i = 1, 64 do if f[i] > 0 then n = n + 1 end end
  return n
end

return function()
  -- registration -----------------------------------------------------------
  do
    local env = new_env()
    local st = init(env)
    for d = 1, 4 do
      local id = 200 + d
      t.ok(env.arc.devices[id] ~= nil, "device " .. id .. " registered")
      t.eq(env.arc.devices[id].port, d, "device " .. d .. " lands on vport " .. d)
      t.eq(env.arc.vports[d].device, env.arc.devices[id], "vport " .. d .. " points at it")
    end
    t.eq(st.cfg.arc_id_base, 200, "id base from config")
    mod.cleanup(st, true)
  end

  -- a real arc keeps its vport --------------------------------------------
  do
    local env = new_env()
    -- the real flow, twice over: matron registers the arc, then the player assigns it to a
    -- port in SYSTEM > DEVICES > ARC, which is what writes the vport's name (the menu does
    -- `dev_type.vports[i].name = name` + update_devices, lua/core/menu/devices.lua)
    env.norns.arc.add(1, "m1000001", "arc", 0)
    local real = env.arc.devices[1]
    t.eq(env.arc.vports[1].device, nil, "registering alone wires nothing (names do not match)")
    env.arc.vports[1].name = real.name
    env.arc.update_devices()
    t.eq(env.arc.vports[1].device, real, "real arc on vport 1 after the assignment")
    local st = pin_rows(init(env))
    t.eq(env.arc.devices[201].port, 2, "virtual 1 goes to vport 2, no collision")
    t.eq(env.arc.devices[202].port, 3, "virtual 2 to vport 3")
    t.eq(env.arc.devices[203].port, 4, "virtual 3 to vport 4")
    t.eq(env.arc.devices[204].port, nil, "virtual 4 has no vport left")
    t.eq(env.arc.vports[1].device, real, "real arc still owns vport 1")
    local got = nil
    env.arc.vports[2].delta = function(n, d) got = n .. ":" .. d end
    env.midi.norns_add(1, "Midi Fighter Twister")
    env.midi.emit(1, { 0xB3, 64 + 12, 64 + 1 }) -- knob 12 = row 4, ring 1
    t.eq(env.arc.devices[204].port, nil, "still no port")
    t.eq(got, nil, "the script on vport 2 does not hear virtual arc 4")
    mod.cleanup(st, true)
    t.ok(env.arc.devices[1] == real, "real arc untouched by cleanup")
  end

  -- wiring the vports is what makes arc.connect() work ---------------------
  do
    local env = new_env()
    local st = pin_rows(init(env))
    -- before the fix, registering the devices left every vport called "none": the script
    -- got a vport with no device, device.port stayed nil, and _norns.arc.delta() dropped
    -- everything. This is the assertion that would have caught the silent no-op on hardware.
    for d = 1, 4 do
      local dev = env.arc.devices[200 + d]
      t.eq(env.arc.vports[d].name, dev.name, "vport " .. d .. " carries the device name")
      t.eq(env.arc.vports[d].device, dev, "vport " .. d .. " is usable by arc.connect")
      t.eq(dev.port, d, "device " .. d .. " knows its port (needed by _norns.arc.delta)")
    end
    local heard = {}
    for k = 1, 4 do
      env.arc.vports[k].delta = function(n, d) heard[#heard + 1] = k .. ":" .. n .. ":" .. d end
    end
    env.midi.norns_add(1, "Midi Fighter Twister")
    env.midi.emit(1, { 0xB3, 64 + 5, 65 }) -- CC 69 = knob 6 = row 2, ring 2, +1 detent
    t.eq(#heard, 1, "exactly one vport hears the turn")
    t.eq(heard[1], "2:2:8", "knob 6 lands on vport 2, ring 2, one detent = 8 arc ticks")
    -- releasing gives the ports back, and nothing keeps pointing at a dead device
    mod.cleanup(st, false)
    for k = 1, 4 do
      t.eq(env.arc.vports[k].name, "none", "vport " .. k .. " released")
      t.eq(env.arc.vports[k].device, nil, "vport " .. k .. " empty")
    end
    t.eq(env.arc.devices[201], nil, "virtual arcs unregistered")
  end

  -- a norns without the arc API must not take the mod down ------------------
  do
    local env = new_env()
    env.norns = {} -- no _norns.arc at all
    local st
    local ok, err = pcall(function() st = init(env) end)
    t.ok(ok, "init survives a norns with no arc API" .. (ok and "" or (": " .. tostring(err))))
    t.eq(st and st.arcs, 0, "no arcs registered, nothing invented")
    t.ok(mod.status(st):find("arcs=0/0", 1, true) ~= nil, "status says so")
    mod.cleanup(st, false)
  end

  -- drawing goes into the frame -------------------------------------------
  do
    local env = new_env()
    local st = init(env)
    local a = env.arc.vports[1] -- arc.connect(1) returns the vport
    a:segment(1, 0, math.pi, 15)
    t.eq(lit(st, 1, 1), 32, "segment fills half of ring 1 into cells")
    a:led(2, 1, 15)
    t.eq(st.slots[1][2].frame[1], 15, "led reaches ring 2 of the same arc")
    a:all(0)
    t.eq(lit(st, 1, 1), 0, "all(0) clears every ring of that arc")
    a:segment(5, 0, 1, 15) -- ring 5 does not exist: ignored, no crash
    t.eq(lit(st, 1, 1), 0, "ring out of range is ignored")
    t.eq(af.N, 64, "sanity")
    mod.cleanup(st, true)
  end

  -- attach: enter + config + first frame, in order -------------------------
  do
    local env = new_env()
    local st = init(env)
    t.eq(#env.sent, 0, "nothing sent before a device appears")
    local dev = env.midi.norns_add(1, "Midi Fighter Twister")
    t.ok(dev.event ~= nil, "the mod claimed dev.event")
    local enter = mft.enter()
    local same = true
    for i = 1, #enter do if env.sent[1].bytes[i] ~= enter[i] then same = false end end
    t.ok(same, "first message is enter native mode")
    t.ok(#env.sent >= 4, "config messages followed (" .. #env.sent .. ")")
    t.eq(st.native, true, "native mode flag")
    mod.cleanup(st, true)
  end

  -- twist -> delta, press -> key -----------------------------------------
  do
    local env = new_env()
    local st = pin_rows(init(env))
    env.midi.norns_add(1, "Midi Fighter Twister")
    local got = {}
    for k = 1, 4 do
      env.arc.vports[k].delta = function(n, d) got[#got + 1] = "d" .. k .. ":" .. n .. ":" .. d end
      env.arc.vports[k].key = function(n, z) got[#got + 1] = "k" .. k .. ":" .. n .. ":" .. z end
    end
    -- knob 5 = second row (arc 2), second column (ring 2), one detent clockwise
    env.midi.emit(1, { 0xB3, 64 + 5, 65 })
    t.eq(got[1], "d2:2:8", "twist -> delta on arc 2 ring 2, scaled x8")
    env.midi.emit(1, { 0xB3, 64 + 5, 63 })
    t.eq(got[2], "d2:2:-8", "negative delta")
    env.midi.emit(1, { 0xB3, 80 + 0, 127 })
    t.eq(got[3], "k1:1:1", "press on first knob -> key(1, 1)")
    env.midi.emit(1, { 0xB3, 80 + 0, 0 })
    t.eq(got[4], "k1:1:0", "release -> key(1, 0)")
    env.midi.emit(1, { 0xB3, 80 + 1, 127 })
    t.eq(#got, 4, "second knob in the row does not press by default")
    t.eq(mod.on_midi_event(st, { 0x90, 60, 100 }), false, "note on is ignored")
    t.eq(mod.on_midi_event(st, { 0xB3, 200, 1 }), false, "unknown CC is ignored")
    mod.cleanup(st, true)
  end

  -- key_from = any, key_n = ring ----------------------------------------
  do
    local env = new_env()
    local st = pin_rows(init(env))
    st.cfg.key_from = "all knobs"
    st.cfg.key_n = "ring"
    env.midi.norns_add(1, "Midi Fighter Twister")
    local var = { nil }
    env.arc.vports[2].key = function(n, z) var[1] = n .. ":" .. z end
    -- knob 7 = row 1 (arc 1) column 3 (ring 4)
    env.midi.emit(1, { 0xB3, 80 + 7, 127 })
    t.eq(var[1], "4:1", "any knob presses, reported as key <ring>")
    mod.cleanup(st, true)
  end

  -- key_from = second knob: only column 2 of each row presses
  do
    local env = new_env()
    local st = pin_rows(init(env))
    st.cfg.key_from = "second knob"
    env.midi.norns_add(1, "Midi Fighter Twister")
    local got = {}
    env.arc.vports[2].key = function(n, z) got[#got + 1] = "k2:" .. n .. ":" .. z end
    -- knob 6 = row 2, column 2 (ring 2) -> presses
    env.midi.emit(1, { 0xB3, 80 + 5, 127 })
    t.eq(#got, 1, "second knob of row 2 presses")
    -- knob 1 = row 1, column 1 -> does not press
    env.midi.emit(1, { 0xB3, 80 + 0, 127 })
    t.eq(#got, 1, "first knob of row 1 does not")
    mod.cleanup(st, true)
  end

  -- key_from = fourth knob: only column 4 of each row presses
  do
    local env = new_env()
    local st = pin_rows(init(env))
    st.cfg.key_from = "fourth knob"
    env.midi.norns_add(1, "Midi Fighter Twister")
    local got = {}
    env.arc.vports[1].key = function(n, z) got[#got + 1] = "k1:" .. n .. ":" .. z end
    -- knob 4 = row 1, column 4 -> presses (fourth knob of row 1, arc 1)
    env.midi.emit(1, { 0xB3, 80 + 3, 127 })
    t.eq(#got, 1, "fourth knob of row 1 presses")
    t.eq(got[1], "k1:1:1", "fourth knob reports key 1 down")
    -- knob 3 = row 1, column 3 -> does not press (third knob, key_from = fourth)
    env.midi.emit(1, { 0xB3, 80 + 2, 127 })
    t.eq(#got, 1, "third knob of row 1 does not")
    mod.cleanup(st, true)
  end

  -- key_from = sides: any side button acts as key(1, z) on arc 1
  do
    local env = new_env()
    local st = pin_rows(init(env))
    st.cfg.key_from = "sides"
    env.midi.norns_add(1, "Midi Fighter Twister")
    local got = {}
    env.arc.vports[1].key = function(n, z) got[#got + 1] = "ks:" .. n .. ":" .. z end
    -- side button 0 (left column top), value 127 = down
    env.midi.emit(1, { 0xB3, 96 + 0, 127 })
    t.eq(#got, 1, "side 0 down -> key(1, 1)")
    t.eq(got[1], "ks:1:1", "side 0 reports key 1 down")
    -- side button 5 (right column bottom), value 0 = up
    env.midi.emit(1, { 0xB3, 96 + 5, 0 })
    t.eq(#got, 2, "side 5 up -> key(1, 0)")
    t.eq(got[2], "ks:1:0", "side 5 reports key 1 up")
    -- a knob press does nothing when key_from = sides
    env.midi.emit(1, { 0xB3, 80 + 0, 127 })
    t.eq(#got, 2, "knob press ignored with key_from = sides")
    mod.cleanup(st, true)
  end

  -- script change: Arc.cleanup() must not make the panel blink -------------
  do
    local env = new_env()
    local st = init(env)
    env.midi.norns_add(1, "Midi Fighter Twister")
    local a = env.arc.vports[1]
    a:segment(1, 0, math.pi, 15)
    env.advance(0.1)
    mod.tick(st)
    local before = #env.sent
    t.ok(before > 0, "the drawing went out")

    for _, dev in pairs(env.arc.devices) do -- what Arc.cleanup() does
      dev:all(0)
      dev:refresh()
    end
    env.advance(0.05)
    mod.tick(st)
    t.eq(#env.sent, before, "no blank sent immediately after cleanup (no blink)")

    a:segment(1, 0, math.pi / 2, 15) -- next script draws in time
    env.advance(0.1)
    mod.tick(st)
    t.eq(count_blacks(env, before + 1), 0, "no black frame when the next script draws")
    mod.cleanup(st, true)
  end

  -- ... but a panel left empty does go dark, after blank_delay ------------
  do
    local env = new_env()
    local st = init(env)
    env.midi.norns_add(1, "Midi Fighter Twister")
    local a = env.arc.vports[1]
    a:segment(1, 0, math.pi, 15)
    env.advance(0.1)
    mod.tick(st)
    for _, dev in pairs(env.arc.devices) do dev:all(0) end
    env.advance(0.05)
    mod.tick(st)
    env.advance(0.4) -- past blank_delay
    mod.tick(st)
    mod.tick(st)
    t.ok(count_blacks(env) > 0, "an empty panel does go dark after the delay")
    mod.cleanup(st, true)
  end

  -- detach sends leave; cleanup(false) unregisters ------------------------
  do
    local env = new_env()
    local st = init(env)
    env.midi.norns_add(1, "Midi Fighter Twister")
    env.midi.norns_remove(1)
    local leave = mft.leave()
    local last = env.sent[#env.sent].bytes
    local same = true
    for i = 1, #leave do if last[i] ~= leave[i] then same = false end end
    t.ok(same, "unplugging sends leave native mode")
    t.eq(st.dev, nil, "device forgotten")
    mod.cleanup(st, false)
    t.eq(env.arc.devices[201], nil, "cleanup without keep_devices unregisters")
    t.eq(env.arc.devices[1], nil, "nothing else was registered")
  end

  -- a device that is not ours is left alone ------------------------------
  do
    local env = new_env()
    local st = init(env)
    local other = env.midi.norns_add(1, "Launchpad Pro")
    t.eq(other.event, nil, "another controller keeps its handler")
    t.eq(st.dev, nil, "not attached to it")
    t.ok(st.cfg.match_name[1] == "twister", "match list from config")
    mod.cleanup(st, true)
  end

  -- per-ring map is real: fit stretches a window over the whole 270 deg -------
  do
    local env = new_env()
    local st = init(env)
    local cfg = require("config")
    local c = cfg.merge(cfg.defaults, nil)
    c.rings[1].map = "fit"
    c.rings[1].fit = { 0, 90 } -- only the first quarter of the arc circle
    mod.set_config(st, c)
    t.eq(st.slots[1][1].opts.map, "fit", "the ring took map = fit")
    t.eq(st.slots[1][1].opts.fit[2], 90, "and its window")
    local a = env.arc.vports[1]
    a:segment(1, 0, math.pi, 15) -- 0..180 deg: half inside the window
    local f = st.slots[1][1].frame
    t.eq(f[8], 15, "cell 8 (39 deg) is inside the window and lit")
    t.eq(f[40], 0, "cell 40 (222 deg) is outside and dropped")
    local out = require("ring_render").render(f, st.slots[1][1].opts, {})
    local lit = 0
    for k = 1, 11 do if out[k] > 0 then lit = lit + 1 end end
    t.ok(lit >= 10, "the fitted window uses almost the whole ring (" .. lit .. " LEDs)")
    mod.cleanup(st, true)
  end

  -- status line ---------------------------------------------------------
  do
    local env = new_env()
    local st = init(env)
    t.ok(mod.status(st):find("no device", 1, true) ~= nil, "status names the missing device")
    env.midi.norns_add(1, "Midi Fighter Twister")
    t.ok(mod.status(st):find("Twister", 1, true) ~= nil, "status names the device")
    mod.cleanup(st, true)
  end

  -- primary_row: which physical row arc 1 / vport 1 draws on ---------------
  do
    local env = new_env()
    local st = init(env)
    local cfg = require("config")
    local c = cfg.merge(cfg.defaults, nil)
    c.primary_row = 2 -- arc 1 on the second row, arc 4 on the first
    c.row_dir = "down"
    mod.set_config(st, c)
    t.eq(st.slots[1][1].knob, 4, "arc 1 ring 1 is knob 5 (index 4)")
    t.eq(st.slots[1][1].row, 2, "arc 1 sits on row 2")
    t.eq(st.slots[4][1].knob, 0, "arc 4 ring 1 is knob 1 (index 0)")
    env.midi.norns_add(1, "Midi Fighter Twister")
    local got = {}
    for k = 1, 4 do
      env.arc.vports[k].delta = function(n, d) got[#got + 1] = k .. ":" .. n .. ":" .. d end
    end
    -- knob 1 (row 1, col 1) now belongs to arc 4, ring 1, on vport 4
    env.midi.emit(1, { 0xB3, 64 + 0, 65 })
    t.eq(got[1], "4:1:8", "knob 1 reaches arc 4 ring 1")
    -- knob 5 (row 2, col 1) is arc 1, ring 1
    env.midi.emit(1, { 0xB3, 64 + 4, 65 })
    t.eq(got[2], "1:1:8", "knob 5 reaches arc 1 ring 1")
    -- and the outgoing frame carries the right knob index
    env.arc.vports[1]:segment(1, 0, 1, 15)
    env.advance(0.1)
    mod.tick(st)
    local last
    for i = #env.sent, 1, -1 do
      if env.sent[i].bytes[7] == mft.RING_SUB then last = env.sent[i].bytes; break end
    end
    t.ok(last ~= nil, "a ring frame was sent")
    t.eq(last[8], 4, "for knob index 4, not 0")
    mod.cleanup(st, true)
  end

  -- the shipped default: arc 1 on the bottom row, arcs stacking upwards -----
  do
    local env = new_env()
    local st = init(env) -- nothing pinned: this is what a fresh install does
    t.eq(st.cfg.primary_row, 4, "arc 1 lives on row 4, the bottom one")
    t.eq(st.cfg.row_dir, "up", "and the arcs go up from there")
    local rows = {}
    for d = 1, 4 do rows[d] = st.slots[d][1].row end
    t.eq(table.concat(rows, ","), "4,3,2,1", "bottom to top are arcs 1..4, with no jump")
    t.eq(st.slots[1][4].knob, 15, "arc 1 ring 4 is knob 16 (bottom right)")
    env.midi.norns_add(1, "Midi Fighter Twister")
    local heard = {}
    for k = 1, 4 do
      env.arc.vports[k].delta = function(n, d) heard[#heard + 1] = k .. ":" .. n .. ":" .. d end
    end
    env.midi.emit(1, { 0xB3, 64 + 15, 65 }) -- bottom right knob
    t.eq(heard[1], "1:4:8", "the bottom right knob turns arc 1 ring 4")
    env.midi.emit(1, { 0xB3, 64 + 0, 65 }) -- top left knob
    t.eq(heard[2], "4:1:8", "the top left knob turns arc 4 ring 1")
    mod.cleanup(st, true)
  end

  -- colours reach the panel, per knob --------------------------------------
  do
    local function rgb_on_panel(env, knob)
      local best
      for i = 1, #env.sent do
        local b = env.sent[i].bytes
        if b[6] == mft.CONFIG_SUB then
          local pos = 7
          while pos + 4 <= #b do
            if b[pos] == 0x01 and b[pos + 1] == knob then
              best = { b[pos + 2], b[pos + 3], b[pos + 4] }
            end
            pos = pos + 5
          end
        end
      end
      return best
    end

    local env = new_env()
    local st = init(env)
    env.midi.norns_add(1, "Midi Fighter Twister")
    local white = rgb_on_panel(env, 0)
    t.eq(white[1], 127, "a fresh install sends white to knob 1")
    t.eq(white[3], 127, "on all three channels")
    mod.set_field(st, "arc_color_4", "red") -- knob 1 is on the top row = arc 4
    local red = rgb_on_panel(env, 0)
    t.eq(red[1], 127, "changing row 4's colour resends the config: red")
    t.eq(red[2], 0, "with no green")
    t.eq(red[3], 0, "and no blue")
    -- brightness is per row, and 0 silences that row's knob LEDs only
    mod.set_field(st, "arc_level_4", 0)
    local dark = rgb_on_panel(env, 0)
    t.eq(dark[1] + dark[2] + dark[3], 0, "brightness 0 turns that row's knob LEDs off")
    local other = rgb_on_panel(env, 12) -- knob 13 = bottom row = arc 1
    t.eq(other[1], 127, "and only that row: the bottom row is still white")
    mod.set_field(st, "arc_level_4", 40)
    local half = rgb_on_panel(env, 0)
    t.eq(half[1], math.floor(127 * 40 / 127), "brightness 40 scales the colour")
    mod.set_field(st, "arc_color_3", "blue") -- the row below the top one
    local below = rgb_on_panel(env, 4) -- knob 5 = row 3, column 1 = arc 3
    t.eq(below[3], 127, "row 3 is blue while row 4 stays red")
    mod.cleanup(st, true)
  end

  -- keepalive: static content sends nothing, then the same frame again ------
  do
    -- knob -> "levels" for every ring block in messages [from..to]
    local function frame_map(env, from, to)
      local m = {}
      for i = from, to do
        local b = env.sent[i].bytes
        local pos = 7
        while pos <= #b - 1 do
          if b[pos] == mft.RING_SUB then
            local lv = {}
            for k = pos + 2, pos + 12 do lv[#lv + 1] = b[k] end
            m[b[pos + 1]] = table.concat(lv, ",")
            pos = pos + 13
          else
            pos = pos + 5
          end
        end
      end
      return m
    end

    local env = new_env()
    local st = pin_rows(init(env))
    env.midi.norns_add(1, "Midi Fighter Twister")
    env.arc.vports[1]:segment(1, 0, 1, 15)
    env.advance(0.1)
    mod.tick(st)
    local n0 = #env.sent
    t.ok(n0 > 0, "the frame was sent")
    local on_panel = frame_map(env, 1, n0)
    t.ok(on_panel[0] ~= nil and on_panel[0]:find("127", 1, true) ~= nil,
      "knob 1 shows the lit segment")
    -- 1 s of a completely static picture: nothing leaves (the keepalive is not due yet)
    env.advance(0.5); mod.tick(st)
    env.advance(0.5); mod.tick(st)
    t.eq(#env.sent, n0, "static content: no traffic at all")
    -- past KEEPALIVE_S it resends what is already on screen
    env.advance(mod.KEEPALIVE_S + 0.1)
    mod.tick(st)
    t.ok(#env.sent > n0, "keepalive resent the frame after " .. mod.KEEPALIVE_S .. " s")
    local ka = frame_map(env, n0 + 1, #env.sent)
    local same, count = true, 0
    for k, v in pairs(ka) do
      count = count + 1
      if on_panel[k] ~= v then same = false end
    end
    t.ok(count > 0, "the keepalive carried " .. count .. " rings")
    t.ok(same, "every ring it resent is byte identical to what was on screen")
    t.ok(ka[0] ~= nil, "including the one that is lit")
    -- never `enter` again: that would reset the panel configuration
    local enter = mft.enter()
    local is_enter = false
    for i = n0 + 1, #env.sent do
      local b = env.sent[i].bytes
      if #b == #enter then
        local eq = true
        for j = 1, #enter do if b[j] ~= enter[j] then eq = false end end
        if eq then is_enter = true end
      end
    end
    t.eq(is_enter, false, "keepalive never re-sends enter")
    -- nothing on the panel (nothing was ever drawn): nothing to keep alive
    local env2 = new_env()
    local st2 = init(env2)
    env2.midi.norns_add(1, "Midi Fighter Twister")
    st2.queue:reset() -- pretend no frame ever reached the device
    local m0 = #env2.sent
    env2.advance(mod.KEEPALIVE_S + 1)
    t.eq(mod.keepalive(st2), false, "keepalive with an empty panel does nothing")
    t.eq(#env2.sent, m0, "and sends nothing")
    mod.cleanup(st2, true)
    mod.cleanup(st, true)
  end

  -- keepalive: idle_minutes stops it, activity restarts it ------------------
  do
    local env = new_env()
    local st = init(env)
    local cfg = require("config")
    local c = cfg.merge(cfg.defaults, nil)
    c.idle_minutes = 1
    mod.set_config(st, c)
    env.midi.norns_add(1, "Midi Fighter Twister")
    env.arc.vports[1]:segment(1, 0, 1, 15)
    env.advance(0.1)
    mod.tick(st)
    local n0 = #env.sent
    env.advance(6)
    mod.tick(st)
    t.ok(#env.sent > n0, "inside the window the keepalive still runs")
    local n1 = #env.sent
    env.advance(70) -- a minute of nothing at all
    mod.tick(st)
    t.eq(#env.sent, n1, "past idle_minutes the device is left alone")
    t.eq(st.keepalive_off, true, "and the state reports it")
    -- any real activity lets the panel be kept awake again
    env.arc.vports[1]:segment(2, 0, 1, 15)
    env.advance(0.1)
    mod.tick(st)
    t.eq(st.keepalive_off, false, "a new frame clears the idle stop")
    t.ok(#env.sent > n1, "and it is sent")
    local n2 = #env.sent
    env.advance(6)
    mod.tick(st)
    t.ok(#env.sent > n2, "keepalive is back")
    -- 0 means never stop (the default)
    local c2 = cfg.merge(cfg.defaults, nil)
    c2.idle_minutes = 0
    mod.set_config(st, c2)
    local n3 = #env.sent
    env.advance(3600)
    mod.tick(st)
    t.ok(#env.sent > n3, "idle_minutes = 0 keeps it alive forever")
    mod.cleanup(st, true)
  end

  -- a script change: norns tears everything down, the mod must re-arm ----------
  -- lua/core/script.lua: clock.cleanup() kills the tick (:77), midi.cleanup() nils
  -- dev.event and replaces midi.add/remove (:69), arc.cleanup() zeroes the frames (:68).
  -- hook.script_post_init then fires; that is the mod's only chance to come back.
  do
    local env = new_env()
    local clk = { runs = 0, cancelled = 0 }
    clk.run = function(f) clk.runs = clk.runs + 1; return 100 + clk.runs, f end
    clk.cancel = function(id) clk.cancelled = clk.cancelled + 1 end
    clk.sleep = function() end
    local st = pin_rows(init(env, { globals = { clock = clk } }))
    t.eq(clk.runs, 1, "the tick coroutine starts on init")
    local dev = env.midi.norns_add(1, "Midi Fighter Twister")
    t.ok(dev.event ~= nil, "device claimed")
    local heard = {}
    env.arc.vports[1].delta = function(n, d) heard[#heard + 1] = n .. ":" .. d end

    env.arc.cleanup()  -- script.lua:68
    env.midi.cleanup() -- script.lua:69
    t.eq(dev.event, nil, "norns nilled dev.event")
    t.ok(env.midi.add ~= st.my_add, "and replaced midi.add")
    env.arc.vports[1].delta = function(n, d) heard[#heard + 1] = n .. ":" .. d end

    mod.rearm(st) -- what the script_post_init hook does
    t.ok(dev.event ~= nil, "dev.event claimed again")
    t.ok(env.midi.add == st.my_add, "midi.add hooked again")
    t.eq(clk.runs, 2, "the tick coroutine was restarted")
    t.ok(env.arc.vports[1].device == env.arc.devices[201], "the vport wiring survived")
    env.midi.emit(1, { 0xB3, 64, 65 })
    t.eq(#heard, 1, "and a turn reaches the script again")
    t.eq(heard[1], "1:8", "knob 1, ring 1, one detent")
    mod.cleanup(st, false)
  end

  -- the core's mod hook is what calls rearm, and it is used when present ------
  do
    local env = new_env()
    local reg = {}
    local fakehook = { script_post_init = {
      register = function(self, name, fn) reg[name] = fn end } }
    local st = init(env, { globals = { hook = fakehook } })
    t.eq(type(reg.mft_arc), "function", "registered as mft_arc in script_post_init")
    env.midi.norns_add(1, "Midi Fighter Twister")
    env.arc.cleanup()
    env.midi.cleanup()
    reg.mft_arc() -- norns calls this at the end of Script.init
    t.ok(env.midi.add == st.my_add, "the hook re-arms the mod")
    t.ok(env.midi.devices[1].event == st.handler, "and re-claims the device")
    mod.cleanup(st, false)
  end

  -- a script that calls init() itself must not leave the old state drawing ------
  do
    local env = new_env()
    local st1 = init(env)
    local a = env.arc.vports[1]
    local st2 = init(env) -- this is what scripts/mft_arc_test.lua does in its init()
    t.ok(st1 ~= st2, "a second state was built")
    t.eq(env.arc.devices[201].port, 1, "the device was re-registered on its vport")
    a:segment(1, 0, math.pi, 15)
    t.eq(lit(st2, 1, 1), 32, "the segment lands in the NEW state's frames")
    t.eq(lit(st1, 1, 1), 0, "and not in the dead one")
    mod.cleanup(st2, false)
  end

  -- nothing calls mod.init() for us: the module must start itself ----------
  -- norns loads a mod with require() only (lua/core/mods.lua:56-63), so a mod that only
  -- defines functions does nothing at boot: no arcs, no claimed device. On hardware that
  -- showed up as "the mod is loaded but nothing happens", which is why this is tested by
  -- loading the source into a sandbox that looks like a running norns.
  do
    local src = io.open("lib/mod.lua", "r")
    t.ok(src ~= nil, "lib/mod.lua readable")
    local code = src:read("a")
    src:close()

    local function fresh(withmidi)
      local env = new_env()
      local said = {}
      local sb = setmetatable({
        require = require, package = package, pcall = pcall,
        os = os, string = string, table = table, math = math, ipairs = ipairs,
        pairs = pairs, type = type, tostring = tostring, error = error, select = select,
        -- what startup.lua has set up before the mods are loaded
        arc = env.arc,
        midi = withmidi and env.midi or nil,
        _norns = env.norns,
        norns = { state = { data = "/nonexistent/" } },
        _path = { code = "", data = "/nonexistent/data/" },
        print = function(s) said[#said + 1] = tostring(s) end,
      }, { __index = _G })
      sb._G = sb -- inside the chunk `_G` must be the sandbox, as `_G` is on the norns
      local chunk = assert(load(code, "@lib/mod.lua", "t", sb))
      local m = chunk()
      return m, env, said
    end

    local m, env, said = fresh(true)
    t.ok(m.state() ~= nil, "loaded with norns' globals present, the mod starts itself")
    t.eq(m.state().arcs, 4, "and registers its four virtual arcs, unasked")
    for d = 1, 4 do
      t.eq(env.arc.vports[d].device, env.arc.devices[200 + d], "vport " .. d .. " wired on load")
    end
    t.ok(#said >= 1 and said[1]:find("4 virtual arcs", 1, true) ~= nil,
      "and says so in maiden: " .. tostring(said[1]))

    local m2, env2 = fresh(false)
    t.ok(m2.state() == nil, "a norns without midi (host tests, a script) is left alone")
    t.eq(next(env2.arc.devices), nil, "nothing registered behind its back")
  end
end

