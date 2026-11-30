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
--
-- ALLOCATION: nothing in put()/flush() creates a table once a key has been seen. Each key
-- owns two stable tables (the pending value and the last sent value) which are overwritten
-- in place, and build() receives two flat reusable arrays instead of a table of entries.
-- Consequence for callers: `build(keys, vals, n)` may return a buffer it owns, and the
-- sender must consume it synchronously (norns' Midi:send copies into a C buffer before
-- returning), because the same buffer will be rewritten on the next flush.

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

-- dst[1..src_n] == src[1..src_n]?  (length passed in: dst's tail may be stale)
local function arr_eq(dst, dlen, src, n)
  if dlen ~= n then return false end
  for i = 1, n do
    if dst[i] ~= src[i] then return false end
  end
  return true
end

-- Copy src[1..n] into the stable table dst and return the new length. table.move is C,
-- the Lua loop is only a fallback (Lua 5.2); this runs 16 times per output tick.
local move = table.move
local function arr_copy(dst, src, n, old_n)
  if old_n and n < old_n then
    for i = n + 1, old_n do dst[i] = nil end
  end
  if move then
    move(src, 1, n, 1, dst)
  else
    for i = 1, n do dst[i] = src[i] end
  end
  return n
end

local Q = {}
Q.__index = Q

-- opts: budget (messages per flush, default 20), batch_size (rings per message, 1),
--       build(keys, vals, n) -> byte array or nil, send(bytes)
function M.new(opts)
  opts = opts or {}
  local self = setmetatable({}, Q)
  self.budget = opts.budget or 20
  self.batch_size = opts.batch_size or 1
  self.build = opts.build
  self.send = opts.send or function() end
  self.last = {}  -- key -> what is on the device (table) or the scalar that was sent
  self.slot = {}  -- key -> stable tables + flags, see slot_of()
  self.order = {}
  self.n_dirty = 0
  self.cfg = {}
  self.keys = {}  -- reusable, handed to build()
  self.vals = {}
  self.sent = 0
  return self
end

-- One slot per key, allocated the first time the key is seen and then reused forever:
--   dt/dlen   pending array value        dirty   is there a pending value?
--   lt/llen   last sent array value      has_last  has anything been sent for this key?
--   dval      pending scalar            lval    last sent scalar
local function slot_of(self, key)
  local s = self.slot[key]
  if not s then
    s = { dt = {}, dlen = 0, dirty = false, is_arr = false,
          lt = {}, llen = 0, has_last = false,
          dval = nil, lval = nil }
    self.slot[key] = s
  end
  return s
end

function Q:put(key, value)
  local s = slot_of(self, key)

  if type(value) == "table" then
    local n = #value
    local was_arr = s.is_arr
    if was_arr and s.dirty and arr_eq(s.dt, s.dlen, value, n) then return false end
    if was_arr and s.has_last and arr_eq(s.lt, s.llen, value, n) then
      -- reverted to what the device already shows: forget the pending value
      if s.dirty then
        s.dirty = false
        self.n_dirty = self.n_dirty - 1
      end
      return false
    end
    if not s.dirty then
      s.dirty = true
      self.order[#self.order + 1] = key
      self.n_dirty = self.n_dirty + 1
    end
    s.is_arr = true
    s.dlen = arr_copy(s.dt, value, n, s.dlen)
    return true
  end

  -- scalar (stock firmware position)
  if s.is_arr == false and s.dirty and s.dval == value then return false end
  if s.is_arr == false and s.has_last and s.lval == value then
    if s.dirty then
      s.dirty = false
      self.n_dirty = self.n_dirty - 1
    end
    return false
  end
  if not s.dirty then
    s.dirty = true
    self.order[#self.order + 1] = key
    self.n_dirty = self.n_dirty + 1
  end
  s.is_arr = false
  s.dval = value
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
    local bytes = self.cfg[1]
    table.remove(self.cfg, 1)
    self.send(bytes)
    n = n + 1
  end
  local keys, vals = self.keys, self.vals
  while n < self.budget and self.n_dirty > 0 do
    local k = 0
    while k < self.batch_size and self.n_dirty > 0 and #self.order > 0 do
      local key = table.remove(self.order, 1)
      local s = self.slot[key]
      if s and s.dirty then
        s.dirty = false
        self.n_dirty = self.n_dirty - 1
        local value
        if s.is_arr then
          -- the pending array becomes the last-sent array: put() only ever writes into
          -- dt, so swapping the two stable tables keeps their roles disjoint
          s.lt, s.dt = s.dt, s.lt
          s.llen, s.dlen = s.dlen, s.llen
          value = s.lt
        else
          s.lval = s.dval
          value = s.dval
        end
        s.has_last = true
        self.last[key] = value
        k = k + 1
        keys[k] = key
        vals[k] = value
      end
    end
    if k == 0 then break end
    local msg = self.build and self.build(keys, vals, k)
    if msg then
      self.send(msg)
      n = n + 1
    end
  end
  self.sent = self.sent + n
  return n
end

-- Forget what was sent (after re-entering native mode everything must be resent).
-- The slot tables stay allocated: nothing is created again after a reset.
function Q:reset()
  self.last = {}
  for _, s in pairs(self.slot) do
    s.dirty, s.has_last = false, false
    s.dlen, s.llen = 0, 0
    s.dval, s.lval = nil, nil
  end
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
