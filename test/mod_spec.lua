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
                 globals = {} }
  for k, v in pairs(over or {}) do opts[k] = v end
  return mod.init(opts)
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
    env.norns.arc.add(1, "m1000001", "arc", 0) -- real arc first, takes vport 1
    local real = env.arc.devices[1]
    t.eq(env.arc.vports[1].device, real, "real arc on vport 1")
    local st = init(env)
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
    local st = init(env)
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
    local st = init(env)
    st.cfg.key_from = "any"
    st.cfg.key_n = "ring"
    env.midi.norns_add(1, "Midi Fighter Twister")
    local var = { nil }
    env.arc.vports[2].key = function(n, z) var[1] = n .. ":" .. z end
    -- knob 7 = row 1 (arc 1) column 3 (ring 4)
    env.midi.emit(1, { 0xB3, 80 + 7, 127 })
    t.eq(var[1], "4:1", "any knob presses, reported as key <ring>")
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
    local st = init(env)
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
end

