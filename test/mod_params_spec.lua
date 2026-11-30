-- test/mod_params_spec.lua -- the settings menu: PARAMETERS > "MOD - MFT ARC".
--
-- Two facts from norns drive everything here: params:get on a missing id raises
-- (paramset.lua:491) and script.clear() empties the parameter set (script.lua:108), so a
-- mod's parameters vanish on every script change and have to be added again.

local fake = require("fake_norns")
local fp = require("fake_params")
local mod = require("mod")
local P = require("mod_params")
local cfgmod = require("config")
local mft = require("mft_proto")

local DIR = "/tmp/mft_arc_params_test/"

local function id(name) return P.PREFIX .. name end

-- the last 11 levels the mod sent for one knob, from the recorded SysEx
local function last_ring_levels(env, knob)
  local best
  for i = 1, #env.sent do
    local b = env.sent[i].bytes
    local pos = 7
    while pos <= #b - 1 do
      if b[pos] == mft.RING_SUB then
        if b[pos + 1] == knob then
          local lv = {}
          for k = pos + 2, pos + 12 do lv[#lv + 1] = b[k] or 0 end
          best = lv
        end
        pos = pos + 13
      else
        pos = pos + 5
      end
    end
  end
  return best
end

local function setup(over)
  os.execute("mkdir -p " .. DIR)
  os.remove(DIR .. cfgmod.FILENAME) -- every test starts from the defaults
  local env = fake.new()
  local t = { now = 0 }
  env.now = function() return t.now end
  env.advance = function(d) t.now = t.now + d end
  local params = fp.new()
  local said = {}
  local opts = {
    arc = env.arc, midi = env.midi, norns = env.norns, now = env.now,
    globals = { params = params }, path = DIR,
    log = function(s) said[#said + 1] = tostring(s) end,
  }
  for k, v in pairs(over or {}) do opts[k] = v end
  local st = mod.init(opts)
  return st, params, said, env, t
end

return function()
  -- the group exists, once, with the configured defaults ------------------
  do
    local st, params = setup()
    t.ok(P.present(params), "the group is in the parameter set after init")
    t.eq(params.groups[1].name, P.GROUP, "group name shown in PARAMETERS")
    t.eq(params:count(), P.n_params + 1, "group + every parameter + the triggers")
    t.eq(params:get(id("row")), 4, "arc 1 on the bottom row by default")
    t.eq(params:get(id("dir")), "up", "and the next arc goes up")
    t.eq(params:get(id("color1")), "white", "every row is white by default")
    t.eq(params:get(id("color4")), "white", "including the last one")
    t.eq(params:get(id("level1")), 127, "and each row's knob LED is at full brightness")
    t.eq(params:get(id("blank")), 250, "blank delay in ms")
    t.eq(params:string(id("blank")), "250 ms", "the menu text, formatter and all")
    t.eq(params:string(id("row")), 4, "a number without a formatter shows its value")
    t.eq(params:string(id("dir")), "up", "an option shows its label")
    t.eq(params:get(id("out")), "frames", "patched firmware output")

    -- idempotent, and no ID collision
    local before = params:count()
    t.eq(P.build(st, params), true, "build again is a no-op that reports success")
    t.eq(params:count(), before, "nothing was added twice")
    t.eq(params.collisions, 0, "and no ID collision was reported")
    mod.cleanup(st, false)
  end

  -- a parameter action reaches the mod ------------------------------------
  do
    local st, params = setup()
    t.eq(st.slots[1][1].row, 4, "arc 1 draws on row 4")
    params:set(id("row"), 1) -- what the menu does when you turn the encoder
    t.eq(st.cfg.primary_row, 1, "cfg follows the parameter")
    t.eq(st.slots[1][1].row, 1, "arc 1 moved to row 1")
    t.eq(st.slots[1][1].knob, 0, "and took knob 1 with it")
    params:set(id("dir"), 2) -- "down"
    t.eq(st.cfg.row_dir, "down", "direction follows the parameter")
    t.eq(st.slots[2][1].row, 2, "arc 2 is now the next row down")

    -- a clamped value is pushed back, so the menu never lies
    params:set(id("floor"), 90)
    params:set(id("bright"), 5)
    t.eq(st.cfg.ceiling, 90, "ceiling was pushed up to the floor")
    t.eq(params:get(id("bright")), 90, "and the menu shows 90, not 5")
    mod.cleanup(st, false)
  end


  -- booleans and scaled numbers -------------------------------------------
  do
    local st, params = setup()
    t.eq(st.cfg.accel, true, "acceleration on by default")
    params:set(id("accel"), 1)
    t.eq(st.cfg.accel, false, "option 1 = off")
    params:set(id("accel"), 2)
    t.eq(st.cfg.accel, true, "option 2 = on")
    params:set(id("dither"), 2)
    t.eq(st.cfg.dither, true, "dither is a boolean too")
    params:set(id("blank"), 1500)
    t.near(st.cfg.blank_delay, 1.5, 1e-9, "ms in the menu, seconds in the config")
    t.eq(params:get(id("blank")), 1500, "and back")
    params:set(id("release"), 250)
    t.eq(st.cfg.tau_release, 250, "plain numbers go through untouched")
    mod.cleanup(st, false)
  end

  -- colours and brightness: one per row (arc), independent -------------------
  do
    local st, params = setup()
    t.eq(st.rgb[1][1][1], 127, "white: red channel")
    t.eq(st.rgb[3][4][2], 127, "white: green channel")
    local red = 5 -- palette_names: white warm amber orange red
    t.eq(cfgmod.palette_names[red], "red", "palette index sanity")
    params:set(id("color1"), red)
    t.eq(st.cfg.arc_color_1, "red", "row 1 colour stored")
    t.eq(st.rgb[1][1][1], 127, "row 1 ring 1 is red now")
    t.eq(st.rgb[1][4][1], 127, "the whole row 1 is red")
    t.eq(st.rgb[1][1][3], 0, "with no blue")
    t.eq(st.rgb[2][1][1], 127, "and row 2 is untouched (still white)")

    -- off is a colour too, and it is per row
    local off = #cfgmod.palette_names_off -- last option = "off"
    t.eq(cfgmod.palette_names_off[off], "off", "off is the last colour option")
    params:set(id("color2"), off)
    t.eq(st.cfg.arc_color_2, "off", "row 2 set to off")
    local c2 = st.rgb[2][1]
    t.eq(c2[1] + c2[2] + c2[3], 0, "row 2 emits no colour")
    t.eq(st.rgb[1][1][1], 127, "row 1 is still red")

    -- brightness per row, independent of the colour
    params:set(id("level1"), 0)
    t.eq(st.cfg.arc_level_1, 0, "row 1 knob LED brightness 0")
    t.eq(cfgmod.level_for(st.cfg, 1), 0, "and level_for agrees")
    t.eq(cfgmod.level_for(st.cfg, 3), 127, "row 3 still full")
    params:set(id("level1"), 50)
    t.eq(st.cfg.arc_level_1, 50, "row 1 brightness back up")
    mod.cleanup(st, false)
  end

  -- the curve menu actually reaches the render (this was the bug) -----------
  do
    local st, params = setup()
    for i, name in ipairs({ "linear", "gamma", "exp", "exp soft", "exp hard", "antilog",
                            "anti gamma", "sigmoid", "contrast", "contrast soft",
                            "contrast hard", "log" }) do
      params:set(id("curve"), i)
      t.ok(st.cfg.curve ~= nil, name .. " sets a curve")
      t.eq(params:get(id("curve")), name, name .. ": the menu shows what was picked")
    end
    -- "exp soft" must not collapse back to gamma
    params:set(id("curve"), 4) -- exp soft
    t.eq(st.cfg.curve, "exp_soft", "exp soft is stored canonically")
    params:set(id("curve"), 2) -- gamma
    t.eq(st.cfg.curve, "gamma", "and gamma is still the default you can go back to")
    mod.cleanup(st, false)
  end

  -- the chosen curve really changes what the panel receives ----------------
  do
    local st, params, _, env = setup()
    env.midi.norns_add(1, "Midi Fighter Twister")
    local knob = st.slots[1][1].knob
    -- one cell at level 8 (of 15) around 12 o'clock on arc 1 ring 1
    for i = 1, 64 do env.arc.vports[1]:led(1, i, 0) end
    env.arc.vports[1]:led(1, 9, 8)
    env.advance(0.5)
    params:set(id("curve"), 1) -- linear
    local lin = last_ring_levels(env, knob)
    params:set(id("curve"), 2) -- gamma (the default you already had)
    local gam = last_ring_levels(env, knob)
    local function peak(lv) local m = 0 for i = 1, 11 do if lv[i] > m then m = lv[i] end end return m end
    t.ok(lin and gam, "the frame reached the panel with both curves")
    t.ok(peak(lin) > 0, "linear lights the cell")
    t.ok(peak(lin) > peak(gam), "gamma is visibly darker than linear at a mid level")
    mod.cleanup(st, false)
  end

  -- the group comes back after a script change ---------------------------
  do
    local st, params = setup()
    params:set(id("row"), 2)
    params:clear() -- script.lua:108
    t.eq(P.present(params), false, "the group is gone after params:clear()")
    mod.rearm(st)  -- what the script_post_init hook does
    t.ok(P.present(params), "rearm puts it back")
    t.eq(params:get(id("row")), 2, "with the value the mod is really using")
    t.eq(st.cfg.primary_row, 2, "config untouched by the round trip")
    mod.cleanup(st, false)
  end

  -- no params table (host tests, a bare script): say so, do not crash -----
  do
    local env = fake.new()
    local st = mod.init({ arc = env.arc, midi = env.midi, norns = env.norns,
                          now = function() return 0 end, globals = {}, path = DIR,
                          log = function() end })
    t.eq(mod.add_params(st), false, "no params table: build reports failure")
    t.eq(mod.set_field(st, "ceiling", 40), true, "the rest of the mod still works")
    t.eq(st.cfg.ceiling, 40, "config still updated")
    mod.cleanup(st, false)
  end

  -- triggers -------------------------------------------------------------
  do
    local st, params, said = setup()
    params:set(id("status"))
    local hit = false
    for _, line in ipairs(said) do if line:find("mft_arc:", 1, true) then hit = true end end
    t.ok(hit, "+ print status prints the status line in maiden")
    local n = #said
    params:set(id("save"))
    t.ok(#said > n, "+ save settings reports where it went")
    mod.cleanup(st, false)
  end

  -- a setting that changes the look repaints at once ------------------------
  do
    local st, params, _, env = setup()
    env.midi.norns_add(1, "Midi Fighter Twister")
    env.arc.vports[1]:segment(1, 0, 1, 15) -- a bar around 12 o'clock on arc 1 ring 1
    env.advance(0.3)
    mod.tick(st) -- let the smoothing settle
    local knob = st.slots[1][1].knob
    local bright = last_ring_levels(env, knob)
    t.ok(bright ~= nil, "the bar reached the panel")
    params:set(id("bright"), 30) -- much dimmer ceiling
    local dim = last_ring_levels(env, knob)
    t.ok(dim ~= nil and bright[6] > dim[6], "a lower brightness repaints immediately, dimmer")
    mod.cleanup(st, false)
  end

  -- settings are written to disk once the menu goes quiet ----------------
  do
    local st, params = setup()
    os.remove(DIR .. cfgmod.FILENAME)
    params:set(id("scale"), 3)
    t.ok(st.cfg_dirty_at ~= nil, "a change marks the config dirty")
    t.eq(mod.maybe_save(st), false, "not written during the delay")
    t.eq(io.open(DIR .. cfgmod.FILENAME, "r"), nil, "nothing on disk yet")
    st.now = function() return 100 end -- jump past SAVE_DELAY
    t.eq(mod.maybe_save(st), true, "written after it")
    t.eq(st.cfg_dirty_at, nil, "and the flag is cleared")
    t.eq(cfgmod.load(DIR .. cfgmod.FILENAME).scale, 3, "the file has the new value")
    mod.cleanup(st, false)
  end
end

