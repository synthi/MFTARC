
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
local mparams = require("mod_params")

local M = {}

local S -- the single runtime state (one MFT at a time)

M.VIRTUAL_SERIAL = "virtual"
M.NAME = "mft_arc"
-- What norns shows in DEVICES > ARC and what a script reads as `a.device.name`. It must NOT
-- contain "arc <n>": scripts sniff the device name (NDLS looks for "arc 2" to detect a 2011
-- arc with two rings), and "mft_arc 2 virtual" answered yes to that question.
M.DEVICE_NAME = "MFTARC"
M.KEEPALIVE_S = 5 -- resend the last frame if nothing was sent for this long

local function default_now(g)
  if g and g.clock and g.clock.get_seconds then
    return function() return g.clock.get_seconds() end
  end
  return function() return os.clock() end
end

-- helper for the two places that need the row direction as a number
local function row_dir(cfg)
  return amap.dir_value(cfg and cfg.row_dir)
end

-- per-slot render options, built once per config change
local function slot_opts(cfg, r)
  return {
    map = r.map, seam = r.seam, gamma = r.gamma, gain = r.gain, fit = r.fit,
    kernel = cfg.kernel, tail_deg = cfg.tail_deg, blur_deg = cfg.blur_deg,
    floor = cfg.floor, ceiling = cfg.ceiling, dither = cfg.dither,
    tau_attack = cfg.tau_attack, tau_release = cfg.tau_release,
    curve = cfg.curve,
    dt = 1 / cfg.rate_hz,
    -- stock-firmware fallback (never allocate inside the tick)
    rc = { offset = r.offset, span = r.span },
  }
end

local function new_state(opts)
  local g = opts.globals or _G
  local st = {
    globals = g,
    log = opts.log or (g and g.print) or print,
    arc = opts.arc or g.arc,
    midi = opts.midi or g.midi,
    norns = opts.norns or g._norns,
    now = opts.now or default_now(g),
    path = opts.path,
    cfg = nil,
    cfg_dir = nil,
    cfg_found = nil,       -- did the file exist at start-up (defaults otherwise)
    cfg_dirty_at = nil,
    save_err = nil,        -- last write error, so the menu can say what went wrong
    save_warned = false,   -- one maiden line per failure, not one per tick
    params = opts.params or (g and g.params),
    rgb = nil,             -- [arc][ring] colour table, built by apply_config
    queue = nil,
    dev = nil,
    native = false,
    arcs = 0,              -- virtual arcs registered with norns (0 = the script will see none)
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
  -- the parameter actions (lib/mod_params) call back into the mod through these
  st.set_field = function(field, value) M.set_field(st, field, value) end
  st.on_status = function() st.log(M.status(st)) end
  st.on_save = function()
    local ok, err = M.save_config(st)
    if ok then
      st.log("mft_arc: settings saved to " .. tostring(st.cfg_dir))
    else
      st.log("mft_arc: settings NOT saved: " .. tostring(err))
    end
  end
  st.on_reload = function()
    local cfg = M.reload_config(st)
    st.log("mft_arc: settings reloaded" .. (cfg and "" or " (no file)"))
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
  st.rgb = cfgmod.rgb_table(cfg)
  local dir = row_dir(cfg)
  for d = 1, amap.ROWS do
    local row = amap.row_for_arc(cfg.primary_row, d, dir)
    for r = 1, amap.COLS do
      local slot = st.slots[d][r]
      slot.opts = slot_opts(cfg, cfg.rings[r])
      slot.knob = amap.knob(row - 1, r - 1)
      slot.row = row
      -- ring_render caches "this frame did not change": a new ceiling or kernel must not be
      -- swallowed by that cache, so drop the memo (the smoothed levels survive in prev)
      if slot.st then slot.st.seen = nil; slot.st.settled = false end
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
  local dir = row_dir(cfg)
  for i = 0, mft.N_KNOBS - 1 do
    local d, r = amap.arc_ring(cfg.primary_row, i, dir)
    local rgb = st.rgb[d][r]
    local kll = cfgmod.level_for(cfg, d)
    local scale = kll / 127
    blocks[#blocks + 1] = mft.block_indicator(i, 1, 0, 0)
    blocks[#blocks + 1] = mft.block_rgb(i,
      math.floor(rgb[1] * scale), math.floor(rgb[2] * scale), math.floor(rgb[3] * scale))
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
  -- if the arcs could not be registered at start-up (an ordering problem, or an API that
  -- was not there yet), the arrival of the device is the next natural moment to try again
  if (st.arcs or 0) == 0 then M.register_arcs(st) end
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
  if not Arc or type(Arc.devices) ~= "table" then return 0, 0 end
  local add = norns and norns.arc and norns.arc.add
  local base = (st.cfg and st.cfg.arc_id_base) or cfgmod.defaults.arc_id_base
  local n = 0
  for d = 1, amap.ROWS do
    local id = base + d
    local dev = Arc.devices[id]
    if not dev and add then
      -- norns' own registration path (lua/core/arc.lua:206): it builds the device table,
      -- puts it in Arc.devices and refreshes the vports. Real arcs get small ids from
      -- matron (dev->id + 1), so ids 201-204 cannot collide with one.
      pcall(add, id, M.VIRTUAL_SERIAL, M.DEVICE_NAME .. " " .. d, nil)
      dev = Arc.devices[id]
    end
    if dev then
      -- always: after a restart the closures must point at the NEW state's frames, or the
      -- script draws into frames nobody sends (the device table survives a re-init)
      decorate(st, dev, d)
      n = n + 1
    end
  end
  st.arcs = n
  return n, M.claim_vports(st)
end

local function our_ids(st)
  local base = (st.cfg and st.cfg.arc_id_base) or cfgmod.defaults.arc_id_base
  return base, function(d) return base + d end
end

local function vlist(st)
  local Arc = st.arc
  local v = Arc and Arc.vports
  if type(v) ~= "table" then return nil end
  return v, #v
end

-- Registering a device is NOT enough to make a script hear it. norns wires device <-> vport
-- by NAME (lua/core/arc.lua:190 Arc.update_devices: `device.name == Arc.vports[i].name`) and
-- a fresh vport is called "none", so without a name match device.port stays nil and
-- _norns.arc.delta() never reaches vports[port].delta: arc.connect(n) hands the script a
-- vport with no device behind it and every turn is dropped in silence. On a real arc the
-- player does this match by hand in DEVICES > ARC; here it is done for them, on FREE vports
-- only, so an arc they assigned keeps its port and the virtual ones take what is left.
function M.claim_vports(st)
  local Arc = st.arc
  local v, nv = vlist(st)
  if not v then return 0 end
  local _, id = our_ids(st)
  local n = 0
  for d = 1, amap.ROWS do
    local dev = Arc.devices[id(d)]
    if dev and dev.name then
      local wired = nil
      for k = 1, nv do
        if v[k].name == dev.name then wired = k end
      end
      if not wired then
        for k = 1, nv do
          if v[k].name == "none" then v[k].name = dev.name; wired = k; break end
        end
      end
      if wired then n = n + 1 end
    end
  end
  if Arc.update_devices then Arc.update_devices() end
  return n
end

function M.release_vports(st)
  local Arc = st.arc
  local v, nv = vlist(st)
  if not v then return 0 end
  local _, id = our_ids(st)
  local n = 0
  for d = 1, amap.ROWS do
    local dev = Arc.devices[id(d)]
    if dev and dev.name then
      for k = 1, nv do
        if v[k].name == dev.name then v[k].name = "none"; n = n + 1 end
      end
    end
  end
  if Arc.update_devices then Arc.update_devices() end
  return n
end

function M.unregister_arcs(st)
  local Arc, norns = st.arc, st.norns
  if not Arc or type(Arc.devices) ~= "table" then return false end
  local rm = norns and norns.arc and norns.arc.remove
  local _, id = our_ids(st)
  M.release_vports(st) -- frees the vport names, and clears device.port with them
  for d = 1, amap.ROWS do
    if Arc.devices[id(d)] then
      if rm then
        -- _norns.arc.remove() indexes Arc.vports[g.port] without checking port ~= nil
        pcall(rm, id(d))
      end
      Arc.devices[id(d)] = nil
    end
  end
  st.arcs = 0
  if Arc.update_devices then Arc.update_devices() end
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
  local d, r = amap.arc_ring(cfg.primary_row, ev.index, row_dir(cfg))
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
    local do_key = false
    if cfg.key_from == "all knobs" then
      do_key = true
    elseif cfg.key_from == "first knob" and r == 1 then
      do_key = true
    elseif cfg.key_from == "second knob" and r == 2 then
      do_key = true
    elseif cfg.key_from == "third knob" and r == 3 then
      do_key = true
    elseif cfg.key_from == "fourth knob" and r == 4 then
      do_key = true
    end
    -- "sides" is handled below; press events never come from side buttons
    if do_key then
      local z = ev.value > 63 and 1 or 0
      local n = (cfg.key_n == "ring") and r or 1
      st.active_at = st.now()
      st.keepalive_off = false
      return emit_key(st, d, n, z)
    end
  elseif ev.kind == "side" then
    if cfg.key_from == "sides" then
      local z = ev.value > 63 and 1 or 0
      st.active_at = st.now()
      st.keepalive_off = false
      -- sides act on arc 1, key 1 ("arc key" = the single arc button);
      -- any side button works indistinctly
      return emit_key(st, 1, 1, z)
    end
  end
  return false -- side buttons only act as the arc key when key_from = "sides"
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
  M.maybe_save(st) -- menu edits are written to disk once the turning stops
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
  -- dev.event == st.handler is the test: after a script change norns' midi.cleanup() nils
  -- dev.event (lua/core/midi.lua:204) and we have to claim it again, even for the device we
  -- already know.
  if st.dev == dev and dev.event == st.handler then return true end
  if not M.is_mft(st, dev) then return false end
  local prev = dev.event
  if prev == st.handler then prev = nil end
  st.handler = function(data)
    M.on_midi_event(st, data)
    if prev then prev(data) end
  end
  dev.event = st.handler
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
  -- norns replaces midi.add/remove with no-ops on every script change (midi.cleanup), so
  -- "hooked" has to mean "our functions are the ones installed right now"
  if st.hooked and (midi.add ~= st.my_add or midi.remove ~= st.my_rem) then st.hooked = false end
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

-- A script change takes everything down (lua/core/script.lua): clock.cleanup() kills the
-- tick coroutine (:77), midi.cleanup() nils dev.event on every device AND replaces
-- midi.add/remove with no-ops (:69), and Arc.cleanup() zeroes the frames of our devices.
-- Without re-arming, the mod works for exactly one script and then goes deaf and blind —
-- silently, which is the worst possible failure. The core has hooks for this
-- (lua/core/hook.lua: script_post_init runs after the new script's init), so the mod
-- re-registers, re-claims the device and restarts its clock. Frames are NOT reset: whatever
-- the new script drew in init() is already in them, and the blank path in paint() handles
-- the "new script draws nothing" case.
function M.rearm(st)
  st = st or S
  if not st then return false end
  st.tick_id = nil     -- the coroutine is gone; cancelling a dead id can error
  M.register_arcs(st)  -- devices survive; a vport may have been released meanwhile
  st.hooked = false
  M.install_hooks(st)  -- re-hooks midi.add/remove and re-claims dev.event
  M.add_params(st)     -- params:clear() wiped our group (script.lua:108)
  M.start_tick(st)
  st.active_at = st.now()
  return true
end

-- norns defines five mod hooks (lua/core/hook.lua:35-41). register() is keyed by name, so
-- registering again after a re-init just replaces the same entry.
local function install_lifecycle_hook(st)
  local g = st.globals
  local ok, h = pcall(require, "core/hook")
  if not ok or type(h) ~= "table" then h = g and g.hook end
  if type(h) ~= "table" then return false end
  local post = h.script_post_init
  if post and post.register then
    post:register(M.NAME, function() if S then M.rearm(S) end end)
  end
  -- SYSTEM > SLEEP tears the Lua side down and coming back is a fresh start: the panel kept
  -- whatever was on it (or lost it while the display was off), so re-arm and repaint all.
  local up = h.system_post_startup
  if up and up.register then
    up:register(M.NAME, function()
      if S then
        M.rearm(S)
        M.repaint(S)
      end
    end)
  end
  -- and write the settings before the power goes away
  local down = h.system_pre_shutdown
  if down and down.register then
    down:register(M.NAME, function() if S then M.save_config(S) end end)
  end
  return (post and post.register ~= nil) or (up and up.register ~= nil)
    or (down and down.register ~= nil)
end

-- Where the mod keeps its own settings: dust/data/mft_arc/. NOT norns.state.data, which is
-- the running script's folder and changes with every script (the mod would then write its
-- config into whatever patch happened to be loaded at boot).
local function config_dir(st)
  local g = st.globals
  local base = g and g._path and g._path.data
  if type(base) == "string" and base ~= "" then
    if base:sub(-1) ~= "/" then base = base .. "/" end
    return base .. M.NAME .. "/"
  end
  local ns = g and g.norns and g.norns.state
  if ns and ns.data then return ns.data end
  return nil
end

-- opts (all optional): globals, arc, midi, norns, now, path (directory)
function M.init(opts)
  opts = opts or {}
  if S then M.cleanup(S, true) end
  local st = new_state(opts)
  local dir = opts.path or config_dir(st)
  local cfg, found = nil, false
  if dir then
    cfg, found = cfgmod.load(cfgmod.path(dir))
  else
    cfg = cfgmod.sanitise(cfgmod.merge(cfgmod.defaults, nil))
  end
  apply_config(st, cfg)
  st.cfg_dir = dir
  st.cfg_found = found
  -- a script change must not leave the previous drawing frozen on the panel
  for d = 1, amap.ROWS do
    for r = 1, amap.COLS do af.all(st.slots[d][r].frame, 0) end
  end
  st.blank_at = st.now() + cfg.blank_delay
  st.active_at = st.now()
  S = st
  local n, wired = M.register_arcs(st)
  M.install_hooks(st)
  M.start_tick(st)
  install_lifecycle_hook(st)
  M.add_params(st)
  -- visible in maiden: with a silent failure the only symptom is "no arcs at all", which is
  -- indistinguishable from the mod not being loaded
  if n == 0 then
    st.log("mft_arc: WARNING no virtual arcs: _norns.arc.add/tabutil is missing")
  else
    st.log(string.format("mft_arc: %d virtual arcs, %d wired to vports%s", n, wired,
      (wired < n) and " (real arcs keep the rest)" or ""))
  end
  st.log(string.format("mft_arc: arc 1 on row %d, settings in PARAMETERS > %s",
    cfg.primary_row, mparams.GROUP))
  if dir then
    st.log(string.format("mft_arc: settings %s %s",
      found and "from" or "(defaults, no file at)", cfgmod.path(dir)))
  end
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

-- One setting changed from the menu (lib/mod_params actions land here). Everything is
-- rebuilt through set_config, which sanitises: the parameter is then pushed back with the
-- sanitised value, so the menu shows what the mod really uses (ceiling >= floor, ...).
-- Colour/velocity/input mode only travel in the config SysEx, so that is resent; the frames
-- are repainted at once instead of waiting for the next tick.
M.SAVE_DELAY = 1.5 -- seconds of quiet before the config is written to disk

function M.set_field(st, field, value)
  st = st or S
  if not st or not st.cfg then return false end
  st.cfg[field] = value
  M.set_config(st, st.cfg)
  mparams.sync(st, st.params)
  if st.dev then
    if st.native then M.send_config(st) end
    M.paint(st, false) -- not forced: an empty panel stays dark
  end
  st.cfg_dirty_at = st.now() -- autosaved by maybe_save() from the tick
  return true
end

function M.save_config(st)
  st = st or S
  if not st or not st.cfg then return false, "no config" end
  st.cfg_dirty_at = nil
  local dir = st.cfg_dir
  if not dir then return false, "no config directory" end
  local ok, err = cfgmod.save(cfgmod.path(dir), st.cfg)
  if ok then
    st.save_err = nil
    st.cfg_found = true
  else
    st.save_err = tostring(err)
  end
  return ok, err
end

-- Re-read the file from disk (the "+ reload settings" trigger), discarding menu edits
-- that were not saved yet.
function M.reload_config(st)
  st = st or S
  if not st then return nil end
  local dir = st.cfg_dir
  if not dir then return nil end
  local cfg, found = cfgmod.load(cfgmod.path(dir))
  if not found then cfg = cfgmod.sanitise(cfgmod.merge(cfgmod.defaults, nil)) end
  st.cfg_dirty_at = nil
  M.set_config(st, cfg)
  mparams.sync(st, st.params)
  if st.dev then
    if st.native then M.send_config(st) end
    M.paint(st, false)
  end
  return cfg
end

-- Write the config once the menu has been quiet for SAVE_DELAY: a number parameter fires
-- its action on every encoder tick, and one file write per tick on an SD card is not kind.
function M.maybe_save(st)
  st = st or S
  if not st or not st.cfg_dirty_at or not st.cfg_dir then return false end
  if st.now() - st.cfg_dirty_at < M.SAVE_DELAY then return false end
  local ok, err = M.save_config(st)
  if not ok and not st.save_warned then
    st.save_warned = true
    st.log("mft_arc: settings NOT saved: " .. tostring(err))
  end
  return ok
end

-- The panel can lose the picture while we are not sending: norns went to SLEEP, the device
-- was re-plugged, another program wrote the LEDs. What we believe is on screen lives in the
-- queue (its dedupe against the last sent value) and in ring_render's identical-frame memo,
-- so both are dropped here: the frames and the smoothed levels survive, and the next paint
-- sends all sixteen rings again.
function M.repaint(st)
  st = st or S
  if not st or not st.queue then return 0 end
  st.queue:reset()
  for d = 1, amap.ROWS do
    for r = 1, amap.COLS do
      local slot = st.slots[d][r]
      if slot.st then slot.st.seen = nil; slot.st.settled = false end
    end
  end
  return M.paint(st, false)
end

-- Scripts drive their own redraw, and some only do it when a dirty flag is set (NDLS paints
-- its arc only when crops.dirty.arc is true). A parameter moved from MIDI or from the menu
-- does not touch that flag, so the ring keeps the old picture while the value changes
-- underneath: the modulated arc sits still until some other knob happens to cause a redraw.
-- Watching the parameter set costs one table lookup per change and one boolean write, and it
-- fixes the ring for every script that uses this pattern.
local function poke_redraw(st)
  local g = st.globals
  local crops = g and g.crops
  local dirty = crops and crops.dirty
  if type(dirty) == "table" then dirty.arc = true end
end

-- Wrap ParamSet:set/set_raw once per parameter set. The parameters' own actions still run:
-- this only observes. `silent` writes (mparams.sync, pset loads) are left alone on purpose.
function M.hook_params(st)
  st = st or S
  if not st then return false end
  local ps = st.params or (st.globals and st.globals.params)
  if type(ps) ~= "table" then return false end
  st.params = ps
  local hook = ps.mft_arc_hook
  if hook then hook.st = st; return true end -- already wrapped: follow the new state
  local prev_set, prev_raw = ps.set, ps.set_raw
  if type(prev_set) ~= "function" then return false end
  hook = { st = st }
  ps.mft_arc_hook = hook
  ps.set = function(self, i, v, silent)
    local r = prev_set(self, i, v, silent)
    if silent ~= true then poke_redraw(hook.st) end
    return r
  end
  if type(prev_raw) == "function" then
    ps.set_raw = function(self, i, v, silent)
      local r = prev_raw(self, i, v, silent)
      if silent ~= true then poke_redraw(hook.st) end
      return r
    end
  end
  return true
end

-- The settings menu. Idempotent, and called again after every script change because
-- script.clear() empties the parameter set (lua/core/script.lua:108).
function M.add_params(st)
  st = st or S
  if not st then return false end
  if not st.params then st.params = st.globals and st.globals.params end
  M.hook_params(st)
  return mparams.build(st, st.params)
end

function M.state() return S end

function M.status(st)
  st = st or S
  if not st then return "mft_arc: not initialised" end
  -- how many of our devices norns actually wired to a vport: this is the number a script
  -- can reach with arc.connect(), and the first thing to check when "nothing happens"
  local wired = 0
  local Arc = st.arc
  if Arc and Arc.devices then
    local _, id = our_ids(st)
    for d = 1, amap.ROWS do
      local dev = Arc.devices[id(d)]
      if dev and dev.port then wired = wired + 1 end
    end
  end
  return string.format(
    "mft_arc: %s | native=%s | arcs=%d/%d | arc1=row%d %s | %d events | %d msgs | %d rings pending%s%s | cfg=%s %s%s",
    st.dev and st.dev.name or "no device", tostring(st.native), wired, st.arcs or 0,
    (st.cfg and st.cfg.primary_row) or 0, (st.cfg and st.cfg.row_dir) or "?",
    st.events, st.msgs,
    st.queue and st.queue:pending() or 0,
    st.cfg and st.cfg.out_mode == "position" and " (stock firmware)" or "",
    st.keepalive_off and " | keepalive idle-off" or "",
    st.cfg_found and "loaded" or "defaults", st.cfg_dir and cfgmod.path(st.cfg_dir) or "?",
    st.save_err and ("  write failed: " .. st.save_err) or "")
end

-- norns loads a mod with require() and NOTHING else (lua/core/mods.lua:56-63: no mod.init()
-- is ever called for us), so a mod that only defines functions does nothing at boot: no arcs
-- in DEVICES, no device claimed, no ticks. That is exactly the failure a script that calls
-- init() by hand would hide. Start here, once, when the norns globals are present; init()
-- stays public so a script can restart it (it cleans up the previous state and keeps the
-- virtual arcs registered).
local function can_autostart()
  local g = _G
  return S == nil
    and type(g) == "table"
    and type(g.arc) == "table" and type(g.midi) == "table"
    and type(g._norns) == "table" and g.norns ~= nil
end

if can_autostart() then
  local ok, err = pcall(M.init)
  if not ok then print("mft_arc: init failed: " .. tostring(err)) end
end

return M
