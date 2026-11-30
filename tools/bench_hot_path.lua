-- tools/bench_hot_path.lua
-- Measures the hot path: script draw -> arc_frame -> ring_render -> out_queue.
-- Run from the repo root:  ~/.local/bin/lua tools/bench_hot_path.lua
--
-- The numbers here are an ESTIMATE (this machine, Lua 5.4). The authoritative figure is
-- printed by scripts/mft_arc_test.lua on the norns itself (F2 in its menu), because
-- matron's Lua 5.3 on ARM is slower and the GC behaves differently.

package.path = "lib/?.lua;" .. package.path

local af = require("arc_frame")
local rr = require("ring_render")
local aq = require("out_queue")
local mft = require("mft_proto")

local RINGS = 4
local TICKS = 2000
local DT = 1 / 60

local frames, states, opts = {}, {}, {}
for r = 1, RINGS do
  frames[r] = af.new()
  states[r] = {}
  opts[r] = {
    map = "compress", seam = "south", gamma = 2.0, gain = 1.0,
    kernel = "linear", tail_deg = 0, blur_deg = 0,
    floor = 0, ceiling = 127, dither = false,
    -- the mod always passes cfg.curve; "gamma" is the default. Set BENCH_CURVE=linear to
    -- compare: on this machine the two are within noise (~236 us vs ~240 us per tick).
    curve = os.getenv("BENCH_CURVE") or "gamma",
    tau_attack = 15, tau_release = 90, dt = DT,
    fit = { -180, 180 },
  }
end

local sent = 0
local pool = {} -- preallocated messages, as mod.lua does
local queue = aq.new({
  budget = 20,
  batch_size = mft.MAX_RING_BLOCKS,
  send = function() sent = sent + 1 end,
  build = function(keys, vals, n)
    local buf = pool[n]
    if not buf then buf = mft.new_ring_msg(n); pool[n] = buf end
    return mft.ring_msg_into(buf, keys, vals, n)
  end,
})

-- a realistic script: a bar that grows, a pair of segments, and a moving dot
local function draw(tick)
  local p = (tick % 120) / 120
  for r = 1, RINGS do
    local f = frames[r]
    af.all(f, 0)
    af.segment(f, 0, p * 6.283, 15)
    if r % 2 == 0 then
      af.segment(f, 0.5, 0.5 + p, 8)
    else
      af.segment(f, p * 6.283, p * 6.283 + 0.2, 15)
    end
  end
end

local function render_all(tick)
  draw(tick)
  local n = 0
  for r = 1, RINGS do
    local out = rr.render(frames[r], opts[r], states[r])
    if out.recomputed then
      queue:put(r - 1, out)
      n = n + 1
    end
  end
  queue:flush()
  return n
end

-- warm up (JIT-less Lua still settles its tables)
for i = 1, 200 do render_all(i) end

collectgarbage("collect")
collectgarbage("stop")
local mem0 = collectgarbage("count")
local t0 = os.clock()
local changes = 0
for i = 1, TICKS do changes = changes + render_all(i) end
local dt = os.clock() - t0
local mem1 = collectgarbage("count")
collectgarbage("restart")

local per_tick = dt / TICKS
local per_ring = per_tick / RINGS
print(string.format("%d ticks, %d rings each, %.3f s total", TICKS, RINGS, dt))
print(string.format("  %.1f us per tick   (%.1f us per ring)", per_tick * 1e6, per_ring * 1e6))
print(string.format("  %.3f %% of a 60 Hz frame (16.67 ms)", per_tick / 0.016667 * 100))
print(string.format("  %d msgs sent, %.1f ring frames per tick", sent, changes / TICKS))
print(string.format("  memory: %.1f KiB over %d ticks -> %.0f bytes per tick",
  mem1 - mem0, TICKS, (mem1 - mem0) * 1024 / TICKS))

-- the smoothing-only path must not allocate at all
local st = {}
local f = af.new()
f[33] = 15
local o = { map = "compress", tau_attack = 15, tau_release = 90, dt = DT, gamma = 2.0 }
for i = 1, 100 do rr.render(f, o, st) end
collectgarbage("collect")
collectgarbage("stop")
local m0 = collectgarbage("count")
for i = 1, 5000 do
  f[33] = 15
  f[34] = 0
  rr.render(f, o, st)
  f[33] = 0
  f[34] = 15
  rr.render(f, o, st)
end
local m1 = collectgarbage("count")
collectgarbage("restart")
print(string.format("  render only (no queue): %.0f bytes per 10000 ticks",
  (m1 - m0) * 1024))
