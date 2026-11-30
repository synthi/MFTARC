
-- lib/mod.lua
-- Runtime half of mft_arc: owns the MIDI device, drives the firmware and presents up to
-- four virtual arc-4 devices (one per row of four knobs) to whatever script is running.
--
-- Two rules taken from the norns source, both quoted in docs/arc-usage-survey.md:
--   * INPUT is dispatched per device AND per vport (lua/core/midi.lua:461:
--     `if d.event then d.event(data) end` ... `if Midi.vports[d.port].event then ...`),
--     so claiming dev.event never steals the handler the script sets with midi.connect().
--   * OUTPUT: Arc.connect(n) returns the VPORT, whose methods are vport.wrap_method
--     closures calling `self.device[method](self.device, ...)`, so replacing the methods
--     on the DEVICE table intercepts a script without patching it.
--
-- Nothing here allocates in the hot path: frames, render states and options live in
-- `st` and are reused; only the outgoing messages are new tables (they must be).
--
-- Machine model: knob (row d, column r) = ring r of virtual arc d. A knob has 11 LEDs,
-- an arc ring 64 cells, so lib/ring_render does 64 -> 11 for every knob.

-- On norns a mod is loaded as `require("<modname>/lib/mod")` and the folder is NOT on
-- package.path, so the siblings below would not resolve by short name. Add it here (the
-- tests keep using `package.path = "lib/?.lua"`, where _path does not exist).
local MODNAME = (... or ""):match("^(.-)/lib/mod$")
if MODNAME and _path and _path.code then
  local lib = _path.code .. MODNAME .. "/lib/"
  if not package.path:find(lib, 1, true) then
    package.path = lib .. "?.lua;" .. package.path
  end
end

local mft = require("mft_proto")
local cfgmod = require("config")
local rr = require("ring_render")
local af = require("arc_frame")
local aq = require("out_queue")
local amap = require("arc_map")
local reduce = require("ring_reduce")

local M = {}

local S -- the single runtime state (one MFT at a time)

M.VIRTUAL_SERIAL = "virtual"
M.NAME = "mft_arc"
M.KEEPALIVE_S = 5 -- resend the last frame if nothing was sent for this long

local function default_now(g)
  if g and g.clock and g.clock.get_seconds then
    return function() return g.clock.get_seconds() end
  end
  return function() return os.clock() end
end

-- per-slot render options, built once per config change
local function slot_opts(cfg, r)
  return {
    map = r.map, seam = r.seam, gamma = r.gamma, gain = r.gain, fit = r.fit,
    kernel = cfg.kernel, tail_deg = cfg.tail_deg, blur_deg = cfg.blur_deg,
    floor = cfg.floor, ceiling = cfg.ceiling, dither = cfg.dither,
    tau_attack = cfg.tau_attack, tau_release = cfg.tau_release,
    dt = 1 / cfg.rate_hz,
    -- stock-firmware fallback (never allocate inside the tick)
    rc = { offset = r.offset, span = r.span },
  }
end

local function new_state(opts)
  local g = opts.globals or _G
  local st = {
    globals = g,
    arc = opts.arc or g.arc,
    midi = opts.midi or g.midi,
    norns = opts.norns or g._norns,
    now = opts.now or default_now(g),
    path = opts.path,
    cfg = nil,
    queue = nil,
    dev = nil,
    native = false,
    events = 0,
    msgs = 0,
    blank_at = nil,
    sent_at = nil,
    last_tick = nil,
    hooked = false,
    prev_add = nil,
    prev_remove = nil,
    ev = {},
    pospool = { 0, 0, 0 }, -- reusable position CC buffer (stock firmware)
    pool = {},             -- reusable ring-frame messages, one per batch size
    keep_keys = {},        -- reusable keepalive batch
    keep_vals = {},
    active_at = nil,       -- last time the picture or an input actually changed
    keepalive_off = false, -- true while the idle stop is in force
    slots = {},
  }
  for d = 1, amap.ROWS do
    st.slots[d] = {}
    for r = 1, amap.COLS do
      st.slots[d][r] = {
        frame = af.new(),
        st = {},
        rst = {},
        out = {},
        knob = amap.knob(d - 1, r - 1),
        row = d,
        opts = nil,
      }
    end
  end
  return st
end

-- Preallocated message per batch size: the output tick never builds byte tables.
local function ring_msg(st, keys, vals, n)
  local buf = st.pool[n]
  if not buf then
    buf = mft.new_ring_msg(n)
    st.pool[n] = buf
  end
  return mft.ring_msg_into(buf, keys, vals, n)
end

local function new_queue(st)
  local cfg = st.cfg
  local frames = (cfg.out_mode ~= "position")
  return aq.new({
    budget = cfg.budget,
    batch_size = frames and mft.MAX_RING_BLOCKS or 1,
    send = function(bytes) return M.send(st, bytes) end,
    -- build(keys, vals, n): n rings, vals[j] holds the 11 levels (or a position)
    build = function(keys, vals, n)
      if not frames then return mft.position_into(st.pospool, keys[1], vals[1]) end
      return ring_msg(st, keys, vals, n)
    end,
  })
end

local function apply_config(st, cfg)
  st.cfg = cfg
  for d = 1, amap.ROWS do
    local row = amap.row_for_arc(cfg.primary_row, d)
    for r = 1, amap.COLS do
      local slot = st.slots[d][r]
      slot.opts = slot_opts(cfg, cfg.rings[r])
      slot.knob = amap.knob(row - 1, r - 1)
      slot.row = row
    end
  end
  st.queue = new_queue(st)
  return cfg
end

-------------------------------------------------------------------------- sending

function M.send(st, bytes)
  local dev = st.dev
  if not dev or not bytes then return false end
  if dev.send then
    dev:send(bytes)
  elseif dev.send_raw then
    dev:send_raw(bytes)
  else
    return false
  end
  st.msgs = st.msgs + 1
  st.sent_at = st.now()
  return true
end

-- indicator + rgb + input mode for all 16 knobs, as few messages as possible
function M.send_config(st)
  local cfg = st.cfg
  local blocks = {}
  for i = 0, mft.N_KNOBS - 1 do
    local r = i % amap.COLS + 1
    local rgb = cfg.rings[r].rgb
    blocks[#blocks + 1] = mft.block_indicator(i, 1, 0, 0)
    blocks[#blocks + 1] = mft.block_rgb(i, rgb[1], rgb[2], rgb[3])
    blocks[#blocks + 1] = mft.block_input_mode(i, cfg.velocity and 1 or 0, 0)
  end
  local msgs = mft.config(blocks, mft.MAX_BLOCKS)
  for i = 1, #msgs do M.send(st, msgs[i]) end
  return #msgs
end

------------------------------------------------------------------------- lifecycle

function M.enter_native(st)
  st.native = true
  M.send(st, mft.enter())
  M.send_config(st)
  st.queue:reset() -- after re-entering, everything must be resent
  return true
end

function M.leave_native(st)
  if st.native then M.send(st, mft.leave()) end
  st.native = false
  st.queue:reset()
end

function M.attach(st, dev)
  if st.dev == dev and st.native then return false end
  if st.dev and st.dev ~= dev then M.leave_native(st) end
  st.dev = dev
  st.active_at = st.now()
  st.keepalive_off = false
  M.enter_native(st)
  M.paint(st, true) -- enter + config + first frame, all in this tick
  return true
end

function M.detach(st)
  if st.dev then M.leave_native(st) end -- always hand the panel back to the banks
  st.dev = nil
  return true
end

------------------------------------------------------------------------- virtual arcs

-- Replace the methods ON THE DEVICE (not on the vport): vport.wrap_method dispatches to
-- self.device[method], so this is what a script's a:segment(...) ends up calling.
local function decorate(st, dev, d)
  local function slot(r) return st.slots[d][r] end
  dev.led = function(self, ring, x, val, rel)
    local s = slot(ring)
    if s then af.led(s.frame, x, val, rel) end
  end
  dev.all = function(self, val, rel)
    for r = 1, amap.COLS do af.all(slot(r).frame, val, rel) end
  end
  dev.segment = function(self, ring, from, to, level, rel)
    local s = slot(ring)
    if s then af.segment(s.frame, from, to, level, rel) end
  end
  -- norns flushes dirty quads here. Our output is time driven, so there is nothing to do
  -- and that is exactly why Arc.cleanup()'s all(0)+refresh() cannot make the panel blink.
  dev.refresh = function(self) end
  dev.intensity = function(self, i) end
  dev.mft_arc = d
end

function M.register_arcs(st)
  local Arc, norns = st.arc, st.norns
  if not Arc or not norns or not norns.arc or not norns.arc.add then return 0 end
  local base = (st.cfg and st.cfg.arc_id_base) or cfgmod.defaults.arc_id_base
  local n = 0
  for d = 1, amap.ROWS do
    local id = base + d
    local dev = Arc.devices[id]
    if not dev then
      -- ids 200+r: real arcs get small ids from matron (dev->id + 1), so no collision
      pcall(norns.arc.add, id, M.VIRTUAL_SERIAL, M.NAME .. " " .. d, nil)
      dev = Arc.devices[id]
    end
    if dev then
      if not dev.mft_arc then decorate(st, dev, d) end
      n = n + 1
    end
  end
  return n
end

function M.unregister_arcs(st)
  local Arc, norns = st.arc, st.norns
  if not Arc or not norns or not norns.arc or not norns.arc.remove then return false end
  local base = (st.cfg and st.cfg.arc_id_base) or cfgmod.defaults.arc_id_base
  for d = 1, amap.ROWS do
    local id = base + d
    if Arc.devices[id] then
      -- _norns.arc.remove() indexes Arc.vports[g.port] without checking port ~= nil
      pcall(norns.arc.remove, id)
      Arc.devices[id] = nil
    end
  end
  return true
end

--------------------------------------------------------------------------- input

local function emit_delta(st, d, ring, delta)
  local Arc = st.arc
  local id = st.cfg.arc_id_base + d
  local dev = Arc and Arc.devices[id]
  if not dev then return false end
  local norns = st.norns
  if norns and norns.arc and norns.arc.delta then
    norns.arc.delta(id, ring, delta) -- norns calls device.delta and vports[port].delta
  end
  if not dev.port then
    -- no free vport (four real arcs already there): deliver to whoever points at us
    for k = 1, 4 do
      local vp = Arc.vports[k]
      if vp and vp.device == dev and vp.delta then vp.delta(ring, delta) end
    end
  end
  return true
end

local function emit_key(st, d, n, z)
  local Arc = st.arc
  local id = st.cfg.arc_id_base + d
  local dev = Arc and Arc.devices[id]
  if not dev then return false end
  local norns = st.norns
  if norns and norns.arc and norns.arc.key then
    norns.arc.key(id, n, z)
  end
  if not dev.port then
    for k = 1, 4 do
      local vp = Arc.vports[k]
      if vp and vp.device == dev and vp.key then vp.key(n, z) end
    end
  end
  return true
end

-- data = { status, d1, d2 } exactly as norns hands it to dev.event
function M.on_midi_event(st, data)
  if not data then return false end
  if not mft.decode_into(st.ev, data[1], data[2], data[3]) then return false end
  local ev = st.ev
  local cfg = st.cfg
  if not cfg then return false end
  local d, r = amap.arc_ring(cfg.primary_row, ev.index)
  st.events = st.events + 1
  if ev.kind == "twist" then
    local delta = amap.scale_delta(ev.value, {
      scale = cfg.scale, accel = cfg.accel, accel_gain = cfg.accel_gain,
    })
    if delta ~= 0 then
      st.active_at = st.now() -- real activity: the keepalive idle stop restarts
      st.keepalive_off = false
      return emit_delta(st, d, r, delta)
    end
    return false
  elseif ev.kind == "press" then
    if cfg.key_from == "any" or r == 1 then
      local z = ev.value > 63 and 1 or 0
      local n = (cfg.key_n == "ring") and r or 1
      st.active_at = st.now()
      st.keepalive_off = false
      return emit_key(st, d, n, z)
    end
  end
  return false -- side buttons are not mapped yet
end

--------------------------------------------------------------------------- output

local function all_empty(st)
  for d = 1, amap.ROWS do
    for r = 1, amap.COLS do
      if af.any(st.slots[d][r].frame) then return false end
    end
  end
  return true
end

-- Render every slot and hand the changed ones to the queue. `force` ignores the blank
-- delay (used right after entering native mode).
function M.paint(st, force)
  local cfg = st.cfg
  local now = st.now()
  local empty = all_empty(st)

  if empty then
    if st.blank_at == nil then
      -- A script that just ended (Arc.cleanup does all(0)+refresh) must not make the
      -- panel blink: wait blank_delay, so the next script's init() cancels the blank.
      st.blank_at = now + cfg.blank_delay
      if force then st.blank_at = now end
    end
    if not force and now < st.blank_at then return 0 end
  else
    st.blank_at = nil
  end

  local dt = nil
  if st.last_tick then
    dt = now - st.last_tick
    if dt < 1 / 240 then dt = 1 / 240 elseif dt > 0.2 then dt = 0.2 end
  end
  st.last_tick = now

  local queue = st.queue
  local changed = false
  for d = 1, amap.ROWS do
    for r = 1, amap.COLS do
      local slot = st.slots[d][r]
      if dt then slot.opts.dt = dt end
      local out = rr.render(slot.frame, slot.opts, slot.st)
      if cfg.out_mode == "position" then
        local pos = reduce.reduce(slot.frame, slot.opts.rc, slot.rst)
        if queue:put(slot.knob, pos.pos) then changed = true end
      elseif out.recomputed then
        -- the queue drops it again if the 11 levels (after smoothing) did not change
        if queue:put(slot.knob, out) then changed = true end
      end
    end
  end
  local sent = queue:flush()
  if changed then
    st.active_at = now
    st.keepalive_off = false
  end
  return sent
end

-- The firmware sleeps its panel after a while without MIDI (Sleep in the utility), and
-- reset_idle_timer() runs on every native SysEx (native_mode.c:298), so resending the
-- frames we already sent keeps it awake. This never sends `enter` (that would reset the
-- panel configuration), only the ring frames: the picture is identical, so it is idem-
-- potent. Nothing is sent when nothing has been drawn, and cfg.idle_minutes > 0 stops it
-- after that much inactivity so the device is allowed to sleep.
function M.keepalive(st)
  if not st.native or not st.dev then return false end
  local cfg = st.cfg
  local now = st.now()
  if st.sent_at and (now - st.sent_at) < M.KEEPALIVE_S then return false end
  if cfg.idle_minutes > 0 and st.active_at and (now - st.active_at) > cfg.idle_minutes * 60 then
    st.keepalive_off = true
    return false
  end
  st.keepalive_off = false
  local queue = st.queue
  local sent = 0

  if cfg.out_mode == "position" then
    for key, value in pairs(queue.last) do
      if type(value) ~= "table" then
        if M.send(st, mft.position_into(st.pospool, key, value)) then sent = sent + 1 end
      end
    end
    return sent > 0
  end

  local keys, vals, k = st.keep_keys, st.keep_vals, 0
  for key, value in pairs(queue.last) do
    if type(value) == "table" then
      k = k + 1
      keys[k] = key
      vals[k] = value
      if k == mft.MAX_RING_BLOCKS then
        if M.send(st, ring_msg(st, keys, vals, k)) then sent = sent + 1 end
        k = 0
      end
    end
  end
  if k > 0 and M.send(st, ring_msg(st, keys, vals, k)) then sent = sent + 1 end
  return sent > 0
end

function M.tick(st)
  st = st or S
  if not st or not st.cfg then return 0 end
  if not st.dev or not st.native then return 0 end -- nothing to draw on
  local n = M.paint(st, false)
  M.keepalive(st)
  return n
end




--------------------------------------------------------------------------- hooks

function M.is_mft(st, dev)
  local name = dev and dev.name
  if type(name) ~= "string" or name == "" then return false end
  name = name:lower()
  local want = (st.cfg and st.cfg.match_name) or cfgmod.defaults.match_name
  for i = 1, #want do
    if name:find(want[i], 1, true) then return true end
  end
  return false
end

function M.on_midi_add(st, dev)
  if st.dev == dev then return true end
  if not M.is_mft(st, dev) then return false end
  local prev = dev.event
  if st.handler == nil or prev ~= st.handler then
    st.handler = function(data)
      M.on_midi_event(st, data)
      if prev then prev(data) end
    end
    dev.event = st.handler
  end
  M.attach(st, dev)
  return true
end

function M.on_midi_remove(st, dev)
  if st.dev ~= dev then return false end
  M.detach(st)
  return true
end

function M.install_hooks(st)
  local midi = st.midi
  if not midi then return false end
  if not st.hooked then
    local prev_add = midi.add
    st.prev_add = prev_add
    st.my_add = function(dev)
      if prev_add then prev_add(dev) end
      M.on_midi_add(st, dev)
    end
    midi.add = st.my_add
    local prev_rem = midi.remove
    st.prev_remove = prev_rem
    st.my_rem = function(dev)
      if prev_rem then prev_rem(dev) end
      M.on_midi_remove(st, dev)
    end
    midi.remove = st.my_rem
    st.hooked = true
  end
  -- devices plugged in before the mod started (or before this script loaded)
  if midi.devices then
    for _, dev in pairs(midi.devices) do M.on_midi_add(st, dev) end
  end
  return true
end

function M.uninstall_hooks(st)
  local midi = st.midi
  if not midi or not st.hooked then return false end
  if st.my_add and midi.add == st.my_add then midi.add = st.prev_add end
  if st.my_rem and midi.remove == st.my_rem then midi.remove = st.prev_remove end
  if st.dev and st.dev.event == st.handler then st.dev.event = nil end
  st.hooked = false
  return true
end

--------------------------------------------------------------------------- lifecycle

function M.start_tick(st)
  local g = st.globals
  if not g or not g.clock or not g.clock.run then return false end
  if st.tick_id then return true end
  st.tick_id = g.clock.run(function()
    while true do
      g.clock.sleep(1 / st.cfg.rate_hz)
      M.tick(st)
    end
  end)
  return true
end

function M.stop_tick(st)
  local g = st.globals
  if st.tick_id and g and g.clock and g.clock.cancel then g.clock.cancel(st.tick_id) end
  st.tick_id = nil
  return true
end

-- opts (all optional): globals, arc, midi, norns, now, path (directory)
function M.init(opts)
  opts = opts or {}
  if S then M.cleanup(S, true) end
  local st = new_state(opts)
  local dir = opts.path
  if not dir then
    local g = st.globals
    if g and g.norns and g.norns.state and g.norns.state.data then
      dir = g.norns.state.data
    end
  end
  local cfg
  if dir then
    cfg = cfgmod.load(cfgmod.path(dir))
  else
    cfg = cfgmod.sanitise(cfgmod.merge(cfgmod.defaults, nil))
  end
  apply_config(st, cfg)
  -- a script change must not leave the previous drawing frozen on the panel
  for d = 1, amap.ROWS do
    for r = 1, amap.COLS do af.all(st.slots[d][r].frame, 0) end
  end
  st.blank_at = st.now() + cfg.blank_delay
  st.active_at = st.now()
  S = st
  M.register_arcs(st)
  M.install_hooks(st)
  M.start_tick(st)
  return st
end

-- keep_devices = true keeps the virtual arcs registered across a script change, so the
-- next script can draw from its own init() without waiting for a re-registration.
function M.cleanup(st, keep_devices)
  st = st or S
  if not st then return false end
  M.stop_tick(st)
  M.uninstall_hooks(st)
  M.detach(st)
  if not keep_devices then M.unregister_arcs(st) end
  for d = 1, amap.ROWS do
    for r = 1, amap.COLS do af.all(st.slots[d][r].frame, 0) end
  end
  if S == st then S = nil end
  return true
end

-- Change the configuration at runtime (mod menu, Phase 4). Everything that depends on it
-- (render options, the outgoing queue, the blank timing) is rebuilt; frames and deltas are
-- untouched, and the queue is reset so the new look is painted immediately.
function M.set_config(st, cfg)
  st = st or S
  if not st then return nil end
  local out = apply_config(st, cfgmod.sanitise(cfg, st.cfg or cfgmod.defaults))
  st.active_at = st.now()
  st.keepalive_off = false
  return out
end

function M.state() return S end

function M.status(st)
  st = st or S
  if not st then return "mft_arc: not initialised" end
  return string.format("mft_arc: %s | native=%s | %d events | %d msgs | %d rings pending%s%s",
    st.dev and st.dev.name or "no device", tostring(st.native), st.events, st.msgs,
    st.queue and st.queue:pending() or 0,
    st.cfg and st.cfg.out_mode == "position" and " (stock firmware)" or "",
    st.keepalive_off and " | keepalive idle-off" or "")
end

return M
