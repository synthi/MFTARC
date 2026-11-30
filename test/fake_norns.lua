-- test/fake_norns.lua
-- A small, faithful stand-in for the parts of norns that mft_arc touches:
--   arc: vports with vport.wrap_method semantics, Arc.devices, update_devices (match by
--        name), _norns.arc.add/delta/key/remove INCLUDING its crashes on purpose
--        (unknown id -> error, remove with port == nil -> error).
--   midi: devices with a per-device event called BEFORE the per-vport event.
-- Everything sent by the mod is appended to `env.sent` as { id = .., bytes = {..} }.

local fake = {}

function fake.new()
  local env = { sent = {} }

  ------------------------------------------------------------------ arc
  local arc = { devices = {}, vports = {} }
  local METHODS = { "led", "all", "refresh", "segment", "intensity" }
  for i = 1, 4 do
    local vp = { name = "none", device = nil, delta = nil, key = nil }
    for _, m in ipairs(METHODS) do
      vp[m] = function(self, ...)
        -- exactly lua/core/vport.lua: no-op without a device
        if self.device then return self.device[m](self.device, ...) end
      end
    end
    arc.vports[i] = vp
  end

  function arc.update_devices()
    for _, device in pairs(arc.devices) do device.port = nil end
    for i = 1, 4 do
      arc.vports[i].device = nil
      for _, device in pairs(arc.devices) do
        if device.name == arc.vports[i].name then
          arc.vports[i].device = device
          device.port = i
        end
      end
    end
  end

  local function arc_new(id, serial, name, dev)
    local device = { id = id, serial = serial, name = name .. " " .. serial, dev = dev,
                     delta = nil, key = nil, remove = nil, port = nil }
    local taken = false
    for i = 1, 4 do
      if arc.vports[i].name == device.name then taken = true end
    end
    if not taken then
      for i = 1, 4 do
        if arc.vports[i].name == "none" then
          arc.vports[i].name = device.name
          break
        end
      end
    end
    return device
  end

  arc.add = function(dev) end
  arc.remove = function(dev) end
  function arc.connect(n) return arc.vports[n or 1] end

  local norns_arc = {}
  function norns_arc.add(id, serial, name, dev)
    local d = arc_new(id, serial, name, dev)
    arc.devices[id] = d
    arc.update_devices()
    if arc.add then arc.add(d) end
  end
  function norns_arc.remove(id)
    local g = arc.devices[id]
    if g then
      -- faithful: this is the line that crashes when device.port is nil
      if arc.vports[g.port].remove then arc.vports[g.port].remove() end
      if arc.remove then arc.remove(g) end
    end
    arc.devices[id] = nil
    arc.update_devices()
  end
  function norns_arc.delta(id, n, delta)
    local device = arc.devices[id]
    if device then
      if device.delta then device.delta(n, delta) end
      if device.port then
        if arc.vports[device.port].delta then arc.vports[device.port].delta(n, delta) end
      end
    else
      error("no entry for arc " .. tostring(id))
    end
  end
  function norns_arc.key(id, n, s)
    local device = arc.devices[id]
    if device then
      if device.key then device.key(n, s) end
      if device.port then
        if arc.vports[device.port].key then arc.vports[device.port].key(n, s) end
      end
    else
      error("no entry for arc " .. tostring(id))
    end
  end

  ------------------------------------------------------------------ midi
  local midi = { devices = {}, vports = {}, add = function(dev) end, remove = function(dev) end }
  for i = 1, 16 do midi.vports[i] = { name = "none", device = nil, event = nil } end

  function midi.norns_add(id, name, devtbl, port)
    local d = {
      id = id,
      name = name,
      dev = devtbl,
      port = port,
      event = nil,
      -- norns' Midi:send copies the bytes into a C buffer before returning
      -- (weaver.cc _midi_send), and the mod reuses its message buffers, so recording a
      -- copy here is both faithful and what makes assertions on old messages meaningful.
      send = function(self, bytes)
        local c = {}
        for i = 1, #bytes do c[i] = bytes[i] end
        env.sent[#env.sent + 1] = { id = id, bytes = c }
      end,
    }
    midi.devices[id] = d
    if midi.add then midi.add(d) end
    return d
  end

  function midi.norns_remove(id)
    local d = midi.devices[id]
    if d then
      if midi.remove then midi.remove(d) end
      if d.remove then d.remove() end
    end
    midi.devices[id] = nil
  end

  function midi.emit(id, data)
    local d = midi.devices[id]
    if not d then return false end
    if d.event then d.event(data) end
    if d.port and midi.vports[d.port] and midi.vports[d.port].event then
      midi.vports[d.port].event(data)
    end
    return true
  end

  env.arc = arc
  env.midi = midi
  env.norns = { arc = norns_arc }
  return env
end

return fake
