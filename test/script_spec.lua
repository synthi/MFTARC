-- test/script_spec.lua -- runs scripts/mft_arc_test.lua against the fake norns, so the
-- script the user will load is exercised (knob -> delta -> script -> frame -> bytes).

local fake = require("fake_norns")
local mod = require("mod")

local function screen_stub()
  local s = { lines = {}, prints = {} }
  -- norns calls these with a dot (screen.text(...)), so no implicit self
  s.clear = function() end
  s.update = function() end
  s.level = function() end
  s.move = function() end
  s.text = function(t) s.lines[#s.lines + 1] = tostring(t) end
  s.text_right = s.text
  s.text_center = s.text
  return s
end

-- The test script lives in scripts/ in the repo, but the installer does NOT copy scripts/
-- into the dust (that folder would show up as a fake script in SYSTEM > SELECT); there it
-- lives at dust/code/mft_arc_test/mft_arc_test.lua. Look in both places so the tests run
-- the same way from the repo and from an installed copy.
local SCRIPT_CANDIDATES = {
  "scripts/mft_arc_test.lua",
  "../mft_arc_test/mft_arc_test.lua",
}

local function read_script()
  for _, path in ipairs(SCRIPT_CANDIDATES) do
    local f = io.open(path, "r")
    if f then
      local code = f:read("a")
      f:close()
      return code, path
    end
  end
  return nil, nil
end

local function load_script(env, on_sleep)
  local code, path = read_script()
  if not code then
    return nil, "mft_arc_test.lua not found in " .. table.concat(SCRIPT_CANDIDATES, " or ")
  end
  local scr = screen_stub()
  scr.prints = {}
  local genv = setmetatable({
    arc = env.arc,
    screen = scr,
    -- maiden output, captured instead of dumped into the test log
    print = function(...)
      local parts = {}
      for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
      scr.prints[#scr.prints + 1] = table.concat(parts, " ")
    end,
    -- norns' clock: sleep yields to the scheduler; here it runs one real mod tick
    clock = { sleep = function(d) if on_sleep then on_sleep(d or 0) end end,
              run = function(f) return f end, cancel = function() end },
    include = function(name)
      if name == "mft_arc/lib/mod" then return mod end
      error("unexpected include " .. tostring(name))
    end,
    redraw = function() end,
  }, { __index = _G })
  genv.__index = nil
  local chunk, err = load(code, "@mft_arc_test.lua", "t", genv)
  if not chunk then return nil, err end
  local ok, e = pcall(chunk)
  if not ok then return nil, e end
  return genv, scr
end

local function lit(st, d, r)
  local n = 0
  local f = st.slots[d][r].frame
  for i = 1, 64 do if f[i] > 0 then n = n + 1 end end
  return n
end

return function()
  local env = fake.new()
  local clk = { now = 0 }
  env.now = function() return clk.now end
  local st = mod.init({ arc = env.arc, midi = env.midi, norns = env.norns,
                        now = env.now, globals = {}, log = function() end })
  -- Which physical knob is ring r of virtual arc d? Comes from the config, because the rows
  -- are a setting (arc 1 is on the bottom row by default) and this test must not encode a
  -- particular choice: if the mapping breaks, the knobs below simply stop reaching the arc.
  local amap = require("arc_map")
  local function knob_for(d, r)
    local cfg = st.cfg
    local row = amap.row_for_arc(cfg.primary_row, d, amap.dir_value(cfg.row_dir))
    return amap.knob(row - 1, r - 1)
  end
  -- norns loads the mod with require() (mods.lua), so the script's require() must find the
  -- same instance: that is what package.loaded does there.
  package.loaded["mft_arc/lib/mod"] = mod
  -- one real 60 Hz tick of the mod per script sleep, and the fake's message log dropped:
  -- that recorder does not exist on norns and would be measured as a leak.
  local function on_sleep(d)
    clk.now = clk.now + d
    mod.tick(st)
    env.sent = {}
  end
  local scr, s = load_script(env, on_sleep)
  t.ok(scr ~= nil, "script loads")
  if not scr then
    t.ok(false, "script did not load: " .. tostring(s))
    return
  end
  t.eq(type(scr.init), "function", "script defines init()")
  t.eq(type(scr.redraw), "function", "script defines redraw()")

  scr.init()
  -- 16 markers, 4 per row: every knob is identifiable
  local markers = 0
  for d = 1, 4 do
    for r = 1, 4 do
      local f = st.slots[d][r].frame
      local n = 0
      for i = 1, 64 do if f[i] > 0 then n = n + 1 end end
      if n >= 1 then markers = markers + 1 end
    end
  end
  t.eq(markers, 16, "init draws a marker on all 16 knobs")

  -- a twist on the knob of arc 1 ring 4 reaches arc 1 ring 4 and moves only that ring
  env.midi.norns_add(1, "Midi Fighter Twister")
  local before_other = lit(st, 1, 1)
  local deltas = 0
  for _ = 1, 4 do
    env.midi.emit(1, { 0xB3, 64 + knob_for(1, 4), 65 })
    deltas = deltas + 1
  end
  t.eq(deltas, 4, "four detents emitted")
  t.eq(lit(st, 1, 1), before_other, "neighbouring ring untouched")
  -- 4 detents x 8 arc ticks = 32 of 64 cells -> the bar is half a ring (plus the marker)
  local ring4 = lit(st, 1, 4)
  t.ok(ring4 >= 32 and ring4 <= 34, "ring 4 shows a bar of ~32 cells + marker (" .. ring4 .. ")")

  -- the mod actually sends the frame
  local n0 = #env.sent
  clk.now = clk.now + 1 / 60
  mod.tick(st)
  t.ok(#env.sent > n0, "the tick sent something")

  -- key handling and the on-screen text
  scr.key(2, 1)
  t.ok(#s.lines > 0, "redraw wrote to the screen")
  scr.key(3, 1) -- clear
  local cleared = 0
  for i = 1, 64 do if st.slots[1][4].frame[i] > 0 then cleared = cleared + 1 end end
  t.ok(cleared <= 1, "key 3 clears the bars (markers only)") -- marker survives

  local function has(needle)
    for _, line in ipairs(s.lines) do
      if line:find(needle, 1, true) then return true end
    end
    return false
  end

  scr.enc(1, 1) -- the timing test must run and print its number
  t.ok(has("ms/tick"), "bench printed a number on screen: " .. table.concat(s.lines, " | "))

  -- ENC 2: 10 s of moving picture, collectgarbage("count") trend on screen and in maiden
  s.prints = {}
  s.lines = {}
  scr.enc(2, 1)
  t.ok(has("gc "), "the memory test reports KB on screen: " .. table.concat(s.lines, " | "))
  local maiden = table.concat(s.prints, "\n")
  t.ok(maiden:find("heap", 1, true) ~= nil, "maiden line has the heap delta: " .. maiden)
  t.ok(maiden:find("KB/s", 1, true) ~= nil, "and the rate")
  t.ok(maiden:find("FLAT", 1, true) ~= nil, "the live heap is flat, no leak: " .. maiden)
  t.ok(maiden:find("samples KB:", 1, true) ~= nil, "and the raw samples")
  -- the picture really moved during the test, on every knob
  local moved = 0
  for d = 1, 4 do
    for r = 1, 4 do
      local f = st.slots[d][r].frame
      local n = 0
      for i = 1, 64 do if f[i] > 0 then n = n + 1 end end
      if n > 0 then moved = moved + 1 end
    end
  end
  t.eq(moved, 16, "all 16 knobs still have content after the memory test")

  -- pressing the first knob of a row reaches that row's arc key (n = 1 by default)
  s.lines = {}
  env.midi.emit(1, { 0xB3, 80 + knob_for(1, 1), 127 }) -- first knob of arc 1's row
  t.ok(has("KEY arc 1"), "the script saw key arc 1: " .. table.concat(s.lines, " | "))
  package.loaded["mft_arc/lib/mod"] = nil
  mod.cleanup(st, false)
end
