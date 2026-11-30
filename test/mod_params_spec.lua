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
    t.eq(params:get(id("colormode")), "single", "one colour everywhere by default")
    t.eq(params:get(id("color")), "white", "white by default")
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

  -- colours: single, per arc, per column ----------------------------------
  do
    local st, params = setup()
    t.eq(st.rgb[1][1][1], 127, "white: red channel")
    t.eq(st.rgb[3][4][2], 127, "white: green channel")
    local red = 5 -- palette_names: white warm amber orange red
    t.eq(cfgmod.palette_names[red], "red", "palette index sanity")
    params:set(id("color"), red)
    t.eq(st.cfg.color, "red", "colour name stored")
    t.eq(st.rgb[2][3][1], 127, "every ring is red now")
    t.eq(st.rgb[2][3][3], 0, "with no blue")

    params:set(id("colormode"), 2) -- "arc"
    t.eq(st.cfg.color_mode, "arc", "mode stored")
    t.eq(st.rgb[1][2], st.cfg.rings[1].rgb, "arc 1 takes the first base colour")
    t.eq(st.rgb[3][1], st.cfg.rings[3].rgb, "arc 3 the third")
    t.eq(st.rgb[1][2], st.rgb[1][3], "and a whole row shares it")

    params:set(id("colormode"), 3) -- "knob"
    t.eq(st.rgb[1][2], st.cfg.rings[2].rgb, "per knob: column 2 takes colour 2")
    t.eq(st.rgb[4][2], st.cfg.rings[2].rgb, "the same in every row")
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

