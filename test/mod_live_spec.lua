-- test/mod_live_spec.lua
-- The three things the mod does to stay honest with the rest of norns:
--   * a parameter changed anywhere (menu, MIDI map, 16n) asks a script that repaints only on
--     a dirty flag (NDLS/crops) to do it, so a modulated ring follows without touching a knob;
--   * repaint() resends the whole panel after a sleep/wake or a re-plug;
--   * the settings file is written even when dust/data/mft_arc does not exist yet, and a
--     write that cannot happen is reported instead of ignored.

local fake = require("fake_norns")
local mod = require("mod")
local cfgmod = require("config")
local params_fake = require("fake_params")

local function nop() end

local function new_env()
  local env = fake.new()
  local t = { now = 0 }
  env.now = function() return t.now end
  env.advance = function(d) t.now = t.now + d end
  return env
end

local function init(env, g)
  return mod.init{ arc = env.arc, midi = env.midi, norns = env.norns, now = env.now,
                   globals = g or {}, log = nop }
end

return function()
  -- a parameter change from anywhere marks the script's arc dirty (NDLS/crops) ------
  do
    local env = new_env()
    local g = { params = params_fake.new(), crops = { dirty = {} } }
    local st = init(env, g)
    g.params:add{ type = "number", id = "cut", min = 0, max = 127, default = 64 }
    g.crops.dirty.arc = nil
    g.params:set("cut", 100) -- what norns' menu_midi_event does for a mapped CC
    t.eq(g.crops.dirty.arc, true, "a parameter changed from MIDI asks the arc to repaint")
    g.crops.dirty.arc = nil
    g.params:set("cut", 90, true) -- silent: mparams.sync and pset loads
    t.eq(g.crops.dirty.arc, nil, "a silent set is left alone")
    local seen
    g.params:set_action("cut", function(v) seen = v end)
    g.params:set("cut", 42)
    t.eq(seen, 42, "the script's own action still runs: we only observe")
    -- installed once: a re-arm or a re-init must not chain wrappers
    local wrapped = g.params.set
    mod.add_params(st)
    t.eq(g.params.set, wrapped, "the hook is installed once, not once per re-arm")
    mod.cleanup(st, true)
    local st2 = init(env, g) -- a second init: same parameter set, new state
    t.eq(g.params.set, wrapped, "a re-init reuses the wrapper")
    g.crops.dirty.arc = nil
    g.params:set("cut", 20)
    t.eq(g.crops.dirty.arc, true, "and it follows the state that is running")
    mod.cleanup(st2, true)
    local env2 = new_env()
    local g2 = { params = params_fake.new() }
    local st2 = init(env2, g2)
    g2.params:add{ type = "number", id = "freq", min = 0, max = 127, default = 64 }
    local ok = pcall(function() g2.params:set("freq", 10) end)
    t.ok(ok, "a script without crops is not disturbed")
    mod.cleanup(st2, true)
  end

  -- repaint(): the panel gets the whole picture again, changed or not -----------------
  do
    local env = new_env()
    local st = init(env)
    env.midi.norns_add(1, "Midi Fighter Twister")
    env.arc.vports[1]:segment(1, 0, 1, 15)
    env.advance(0.1)
    mod.tick(st)
    local n0 = #env.sent
    t.ok(n0 > 0, "the frame reached the device")
    env.advance(0.1); mod.tick(st)
    t.eq(#env.sent, n0, "a static picture sends nothing")
    local sent = mod.repaint(st)
    t.ok(sent > 0, "repaint() sends again")
    t.ok(#env.sent > n0, "even though nothing changed")
    mod.cleanup(st, true)
  end

  -- the settings file: created when missing, reported when impossible ------------------
  do
    local base = "/tmp/mftarc_live_spec"
    os.execute("rm -rf " .. base)
    local path = cfgmod.path(base .. "/data/")
    local ok, err = cfgmod.save(path, cfgmod.defaults)
    t.eq(ok, true, "save() creates the directory it needs: " .. tostring(err))
    local back, found = cfgmod.load(path)
    t.eq(found, true, "and the file reads back")
    t.eq(back.curve, cfgmod.defaults.curve, "with the values inside")
    local ok2, err2 = cfgmod.save("/dev/null/nope/mft_arc.conf", cfgmod.defaults)
    t.eq(ok2, false, "a path that cannot be created is reported, not ignored")
    t.ok(type(err2) == "string" and #err2 > 0, "with the io error: " .. tostring(err2))
  end

  -- the device name: what it is, and not what NDLS sniffs for ------------------------
  do
    local env = new_env()
    local st = init(env)
    t.eq(env.arc.devices[201].name, "MFTARC 1 virtual", "the device says what it is")
    t.eq(env.arc.devices[202].name:match("arc 2"), nil,
      "and does not answer NDLS' arc 2011 sniff (ndls.lua:27)")
    t.eq(env.arc.vports[1].device, env.arc.devices[201], "still wired by name")
    mod.cleanup(st, true)
  end

  -- lifecycle hooks: wake repaints, sleep saves --------------------------------------
  do
    local env = new_env()
    local regd = {}
    local function hookset(name)
      return { register = function(self, n, f) regd[name] = f end }
    end
    local base = "/tmp/mftarc_live_spec_hooks"
    os.execute("rm -rf " .. base)
    local dir = base .. "/data/"
    local g = {
      hook = { script_post_init = hookset("post_init"),
               system_post_startup = hookset("startup"),
               system_pre_shutdown = hookset("shutdown") },
      _path = { data = dir, code = "" },
      params = params_fake.new(),
    }
    local st = init(env, g)
    t.ok(regd.post_init and regd.startup and regd.shutdown,
      "script_post_init, system_post_startup and system_pre_shutdown are all registered")
    env.midi.norns_add(1, "Midi Fighter Twister")
    env.arc.vports[1]:segment(1, 0, 1, 15)
    env.advance(0.1)
    mod.tick(st)
    local n0 = #env.sent
    regd.startup()
    t.ok(#env.sent > n0, "coming back from sleep repaints the panel")
    mod.set_field(st, "primary_row", 2)
    t.eq(st.cfg_found, false, "no settings file at start-up: defaults")
    regd.shutdown()
    -- the mod keeps its file in dust/data/mft_arc/, next to the mod's own folder
    local back, found = cfgmod.load(cfgmod.path(dir .. "mft_arc/"))
    t.eq(found, true, "SYSTEM > SLEEP wrote the settings file")
    t.eq(back.primary_row, 2, "with the value set from the menu")
    t.eq(st.cfg_found, true, "and the state knows the file is there now")
    mod.cleanup(st, true)
  end
end
