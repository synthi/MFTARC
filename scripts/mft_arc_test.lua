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
-- Controls:  ENC 1 = run the timing test   KEY 2 = markers on/off   KEY 3 = clear
-- The timing test prints to maiden (the number that matters is ms per 60 Hz tick).

local MFT = nil
local ok, m = pcall(include, "mft_arc/lib/mod")
if ok and m then MFT = m end

local N_ARCS = 4
local a = {}          -- a[d] = virtual arc d (vport d)
local pos = {}        -- pos[knob 1..16] accumulated delta
local flash = {}      -- flash[d] = 1 while the row's key is held
local show_markers = true
local last = "waiting for the mod..."
local bench = nil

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
-- os.clock() is CPU time, which is what we care about on a 1 GHz norns.
local function run_bench(ticks)
  if not MFT or not MFT.state() then return "mod not loaded" end
  local st = MFT.state()
  ticks = ticks or 600 -- 10 s at 60 Hz
  local dev = st.dev
  st.dev = nil -- measure the render path, do not flood the USB port
  local t0 = os.clock()
  for _ = 1, ticks do MFT.paint(st, false) end
  local dt = os.clock() - t0
  st.dev = dev
  MFT.paint(st, false) -- resend what is on screen
  local per = dt / ticks * 1000
  return string.format("%.2f ms/tick (%.1f%% of 16.7 ms)", per, per / 16.667 * 100)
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
  if n == 1 then
    bench = run_bench()
    redraw()
  end
end

function redraw()
  screen.clear()
  screen.level(15)
  screen.move(0, 10)
  screen.text("mft_arc test")
  screen.level(4)
  screen.move(0, 22)
  screen.text(MFT and "mod loaded" or "MOD NOT LOADED")
  screen.level(10)
  screen.move(0, 38)
  screen.text(last)
  if bench then
    screen.level(15)
    screen.move(0, 52)
    screen.text(bench)
  else
    screen.level(4)
    screen.move(0, 52)
    screen.text("enc1: timing test")
  end
  screen.level(2)
  screen.move(0, 62)
  screen.text(show_markers and "key2: markers off" or "key2: markers on")
  screen.update()
end
