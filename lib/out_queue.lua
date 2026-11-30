-- lib/out_queue.lua
-- PURE. Dirty tracking + rate limited output queue.
--
-- Two kinds of traffic:
--   * config SysEx (enter/leave, indicator, rgb, input mode): prebuilt byte arrays,
--     highest priority, sent first and one message at a time.
--   * ring state (11 levels per ring with the patched firmware, or a position CC with
--     the stock one): only the latest value per ring is kept, and several rings share
--     one message, so a flush packs up to `batch_size` rings into a single send.
--
-- Guarantees:
--   * a value identical to the last sent one is dropped (no traffic for a static ring);
--   * a pending value is superseded by a newer one, never queued twice;
--   * at most `budget` messages leave per flush(), config first;
--   * fair: rings are served in the order they became dirty.

local M = {}

-- Shallow compare: scalars by value, arrays element by element.
function M.equal(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  local n = #a
  if n ~= #b then return false end
  for i = 1, n do
    if a[i] ~= b[i] then return false end
  end
  return true
end

local function copy(v)
  if type(v) ~= "table" then return v end
  local t = {}
  for i = 1, #v do t[i] = v[i] end
  return t
end

local Q = {}
Q.__index = Q

-- opts: budget (messages per flush, default 20), batch_size (rings per message, 1),
--       build(entries) -> byte array or nil, send(bytes), equal(a,b)
function M.new(opts)
  opts = opts or {}
  local self = setmetatable({}, Q)
  self.budget = opts.budget or 20
  self.batch_size = opts.batch_size or 1
  self.build = opts.build
  self.send = opts.send or function() end
  self.equal = opts.equal or M.equal
  self.last = {}
  self.dirty = {}
  self.order = {}
  self.n_dirty = 0
  self.cfg = {}
  self.sent = 0
  return self
end

function Q:put(key, value)
  local pending = self.dirty[key]
  if pending ~= nil and self.equal(pending, value) then
    return false -- already queued with this value
  end
  local last = self.last[key]
  if last ~= nil and self.equal(last, value) then
    -- reverted to what is already on screen: forget the pending value
    if pending ~= nil then
      self.dirty[key] = nil
      self.n_dirty = self.n_dirty - 1
    end
    return false
  end
  if self.dirty[key] == nil then
    self.order[#self.order + 1] = key
    self.n_dirty = self.n_dirty + 1
  end
  self.dirty[key] = copy(value)
  return true
end

-- High priority, prebuilt message (byte array).
function Q:put_cfg(bytes)
  self.cfg[#self.cfg + 1] = bytes
end

function Q:pending() return self.n_dirty end
function Q:cfg_pending() return #self.cfg end

function Q:flush()
  local n = 0
  while n < self.budget and #self.cfg > 0 do
    local bytes = table.remove(self.cfg, 1)
    self.send(bytes)
    n = n + 1
  end
  local entries = {}
  while n < self.budget and self.n_dirty > 0 do
    local k = 0
    while k < self.batch_size and #self.order > 0 do
      local key = table.remove(self.order, 1)
      local value = self.dirty[key]
      if value ~= nil then
        self.dirty[key] = nil
        self.n_dirty = self.n_dirty - 1
        self.last[key] = value
        k = k + 1
        entries[k] = { key = key, value = value }
      end
      if self.n_dirty == 0 then break end
    end
    if k == 0 then break end
    for i = k + 1, #entries do entries[i] = nil end
    local msg = self.build and self.build(entries)
    if msg then
      self.send(msg)
      n = n + 1
    end
  end
  self.sent = self.sent + n
  return n
end

-- Forget what was sent (after re-entering native mode everything must be resent).
function Q:reset()
  self.last = {}
  self.dirty = {}
  self.order = {}
  self.n_dirty = 0
  self.cfg = {}
  self.sent = 0
end

-- Change the rate limit on the fly (mod menu).
function Q:set_budget(messages)
  if messages and messages >= 1 then self.budget = messages end
end

return M
