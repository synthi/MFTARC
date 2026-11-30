-- scripts/mft_arc_test.lua
-- HARDWARE TEST for the mft_arc mod: 16 knobs -> up to 4 virtual arcs (one per row).
--
-- Install: copy this file to ~/dust/code/mft_arc_test/mft_arc_test.lua on the norns,
-- enable the mod (SYSTEM > MODS > mft_arc), then SELECT this script.
--
-- What you should see, on every knob:
--   * a MARKER: one LED whose position identifies the knob (knob 1 = 7:30, knob 16 =
--     just before it), so a wrong knob->ring mapping is obvious at a glance;
--   * a BAR: grows clockwise from 12 o'clock as you turn that knob;
--   * press knob 1 of each row (or any knob, see config key_from): the whole row
--     flashes its markers. That is the arc key.
--
-- Controls:  ENC 1 = CPU test (render path)   ENC 2 = 10 s memory test (full path)
--            KEY 2 = markers on/off            KEY 3 = clear
-- Both tests print to maiden; the numbers that matter are ms per 60 Hz tick and whether
-- the Lua heap grows while the picture moves.

-- The mod is loaded by norns with require() (lua/core/mods.lua: `require(package_path)`),
-- so require() here returns THE SAME instance, with its live state. include() would run the
-- file again and hand back a second, empty module (state() == nil), which would make both
-- tests silently do nothing. include() stays as a fallback for a copy that is not on
-- package.path.
local MFT = nil
do
  local ok, m = pcall(require, "mft_arc/lib/mod")
  if ok and type(m) == "table" then
    MFT = m
  else
    local ok2, m2 = pcall(include, "mft_arc/lib/mod")
    if ok2 and type(m2) == "table" then MFT = m2 end
  end
end

local N_ARCS = 4
local a = {}          -- a[d] = virtual arc d (vport d)
local pos = {}        -- pos[knob 1..16] accumulated delta
local flash = {}      -- flash[d] = 1 while the row's key is held
local show_markers = true
local last = "waiting for the mod..."
local bench = nil     -- ms/tick string from ENC 1
local gcrep = nil     -- { samples = {...}, growth = KB, rate = KB/s, flat = bool }
local busy = false

local function knob(d, r) return (d - 1) * 4 + r end

-- 16 distinct marker positions, spread over the 64 cells of a ring
local function marker_cell(k) return (k - 1) * 4 + 1 end

local function paint()
  for d = 1, N_ARCS do
    local p = a[d]
    if p then
      for r = 1, 4 do
        local k = knob(d, r)
        -- bar: 0..tau is the full ring, so pos in cells / 64 * tau
        local frac = (pos[k] % 64) / 64
        p:segment(r, 0, frac * 6.283, 15)
        if show_markers then
          -- written after the segment: led() only touches its own cell
          p:led(r, marker_cell(k), flash[d] == 1 and 15 or 4)
        end
        p:refresh()
      end
    end
  end
end

function init()
  for d = 1, N_ARCS do
    a[d] = arc.connect(d)
    for r = 1, 4 do pos[knob(d, r)] = 0 end
  end
  for i = 1, 16 do pos[i] = pos[i] or 0 end
  for d = 1, N_ARCS do
    local p = a[d]
    if p then
      p.delta = function(n, delta)
        last = string.format("arc %d ring %d  %+d", d, n, delta)
        pos[knob(d, n)] = pos[knob(d, n)] + delta
        paint()
        redraw()
      end
      -- norns reports `n` as the ring/encoder index (matron: lua_pushinteger(n+1)), so
      -- with the default key_n = "one" the single arc-2025 button always arrives as 1
      p.key = function(n, z)
        last = string.format("KEY arc %d n=%d z=%d", d, n, z)
        flash[d] = z
        paint()
        redraw()
      end
    end
  end
  paint()
  redraw()
end

-- CPU test: how long does the mod's own output stage take for 4 arcs?
-- os.clock() is CPU time, which is what we care about on a 1 GHz norns. The device is
-- detached so this measures render+queue, not USB; ENC 2 covers the full path.
local function run_bench(ticks)
  if not MFT or not MFT.state() then return "mod not loaded" end
  local st = MFT.state()
  ticks = ticks or 600 -- 10 s at 60 Hz
  local dev = st.dev
  st.dev = nil -- do not flood the USB port
  local t0 = os.clock()
  for _ = 1, ticks do MFT.paint(st, false) end
  local dt = os.clock() - t0
  st.dev = dev
  MFT.paint(st, false) -- resend what is on screen
  local per = dt / ticks * 1000
  return string.format("%.2f ms/tick (%.1f%% of 16.7 ms)", per, per / 16.667 * 100)
end

-- Memory test: 10 s of a MOVING picture through the whole path (frames really sent).
-- collectgarbage("count") is the Lua heap in KB. Each sample is taken AFTER a full
-- collection, so it measures the LIVE set: pending garbage (the GC lets the heap grow to
-- twice its live size before it collects) would otherwise look like a leak. 10 full
-- collections in 10 s cost nothing.
local function run_gc(seconds)
  if not MFT or not MFT.state() then return nil end
  local st = MFT.state()
  local n = math.floor((seconds or 10) * 60)
  collectgarbage("collect")
  local samples = { collectgarbage("count") }
  for i = 1, n do
    for k = 1, 16 do pos[k] = (pos[k] + 1) % 64 end
    paint()                 -- the frames change every tick: render + send every tick
    clock.sleep(1 / 60)     -- yields, so the mod's own 60 Hz tick runs too
    if i % 60 == 0 then
      collectgarbage("collect")
      samples[#samples + 1] = collectgarbage("count")
    end
  end
  local first, lastk = samples[1], samples[#samples]
  local growth = lastk - first
  local ns = #samples - 1                       -- one sample per second
  local half = math.max(1, math.floor(ns / 2))  -- index of the middle sample
  local first_half = samples[half + 1] - samples[1]
  local second_half = samples[ns + 1] - samples[half + 1]
  local slope = second_half / math.max(1, ns - half) -- KB per second, second half
  return {
    samples = samples,
    growth = growth,
    rate = growth / math.max(1, ns),
    first_half = first_half,
    second_half = second_half,
    slope = slope,
    -- flat = the live set stopped growing: a leak is a steady rise in the second half
    flat = (second_half < 16) and (slope < 2),
    sent = st.msgs,
  }
end

function key(n, z)
  if z == 0 then return end
  if n == 2 then
    show_markers = not show_markers
    paint()
  elseif n == 3 then
    for i = 1, 16 do pos[i] = 0 end
    last = "cleared"
    paint()
  end
  redraw()
end

function enc(n, d)
  if busy then return end
  if n == 1 then
    busy = true
    bench = run_bench()
    print("mft_arc ENC1 (render+queue, device detached): " .. bench)
    last = "enc1: cpu test"
    busy = false
    redraw()
  elseif n == 2 then
    busy = true
    last = "enc2: measuring 10 s..."
    redraw()
    gcrep = run_gc(10)
    busy = false
    if gcrep then
      local s = gcrep.samples
      last = string.format("enc2: gc %+.1f KB", gcrep.growth)
      print(string.format("mft_arc ENC2 (full path, %d msgs): live heap %+.2f KB over %d s, %.3f KB/s, 1st half %+.2f, 2nd half %+.2f (%.2f KB/s) -> %s",
        gcrep.sent, gcrep.growth, #s - 1, gcrep.rate, gcrep.first_half, gcrep.second_half,
        gcrep.slope,
        gcrep.flat and "FLAT (no leak)" or "STILL GROWING (check the queue)"))
      print("  samples KB: " .. table.concat(s, " "))
    end
    redraw()
  end
end

local SPARK = ".:-=+*#%@"

local function sparkline(samples)
  local lo, hi = math.huge, -math.huge
  for i = 1, #samples do
    if samples[i] < lo then lo = samples[i] end
    if samples[i] > hi then hi = samples[i] end
  end
  local span = hi - lo
  local out = {}
  for i = 1, #samples do
    local idx = 1
    if span >= 0.5 then
      idx = 1 + math.floor((samples[i] - lo) / span * (#SPARK - 1) + 0.5)
    end
    out[i] = SPARK:sub(idx, idx)
  end
  return table.concat(out)
end

function redraw()
  screen.clear()
  screen.level(15)
  screen.move(0, 10)
  screen.text("mft_arc test")
  screen.level(4)
  screen.move(0, 20)
  screen.text(MFT and (last or ""):sub(1, 21) or "MOD NOT LOADED")
  screen.level(15)
  screen.move(0, 32)
  screen.text(bench or "enc1: cpu test")
  screen.level(10)
  screen.move(0, 44)
  if gcrep then
    screen.text(string.format("gc %+.1f KB/%ds %s", gcrep.growth, #gcrep.samples - 1,
      gcrep.flat and "flat" or "GROWING"))
  else
    screen.text("enc2: memory 10 s")
  end
  screen.level(4)
  screen.move(0, 54)
  screen.text(gcrep and sparkline(gcrep.samples) or "1 sample per second")
  screen.level(2)
  screen.move(0, 63)
  screen.text(show_markers and "key2 markers off" or "key2 markers on")
  screen.update()
end
