-- test/out_queue_spec.lua -- dirty tracking, priority, budget, superseding.

local oq = require("out_queue")

local function copy(t)
  if type(t) ~= "table" then return t end
  local c = {}
  for i = 1, #t do c[i] = t[i] end
  return c
end

local function newq(opts)
  local sent = {}
  opts = opts or {}
  -- build() may hand back a buffer the queue reuses, so the recorder copies it
  opts.send = function(bytes) sent[#sent + 1] = copy(bytes) end
  local q = oq.new(opts)
  return q, sent
end

local function frames(keys, vals, n)
  local k = {}
  for i = 1, n do k[i] = keys[i] end
  return "B" .. table.concat(k, ",")
end

return function()
  -- equal
  t.eq(oq.equal(1, 1), true, "equal scalars")
  t.eq(oq.equal(1, 2), false, "different scalars")
  t.eq(oq.equal({ 1, 2 }, { 1, 2 }), true, "equal arrays")
  t.eq(oq.equal({ 1, 2 }, { 1, 2, 3 }), false, "different length")
  t.eq(oq.equal(nil, nil), true, "nil equal")

  -- only changes are queued
  local q, sent = newq({ build = frames })
  t.eq(q:put(1, { 1, 2, 3 }), true, "first value queues")
  t.eq(q:put(1, { 1, 2, 3 }), false, "same value dropped")
  t.eq(q:pending(), 1, "one pending")
  t.eq(q:flush(), 1, "one message sent")
  t.eq(sent[1], "B1", "built from the ring key")
  t.eq(q:flush(), 0, "nothing changed, nothing sent")
  t.eq(q:put(1, { 1, 2, 3 }), false, "equal to last sent -> dropped")
  t.eq(q:pending(), 0, "no pending change")

  -- superseding: two puts before a flush -> one message with the newest value
  q, sent = newq({ build = frames })
  q:put(1, { 9, 9, 9 })
  q:put(1, { 7, 7, 7 })
  t.eq(q:pending(), 1, "superseded, still one pending")
  q:flush()
  t.eq(#sent, 1, "one message")
  q:put(2, { 7, 7, 7 })
  q:put(2, { 7, 7, 7 })
  t.eq(q:pending(), 1, "still deduplicated after a send")

  -- revert before the flush: the pending value disappears
  q, sent = newq({ build = frames })
  q:put(1, { 5 })
  q:flush()
  q:put(1, { 6 })
  q:put(1, { 5 })
  t.eq(q:pending(), 0, "reverted to the sent value -> nothing pending")
  t.eq(q:flush(), 0, "and nothing sent")

  -- batching: 4 rings into one message
  q, sent = newq({ build = frames, batch_size = 4 })
  for k = 1, 4 do q:put(k, { k }) end
  t.eq(q:flush(), 1, "four rings in one message")
  t.eq(sent[1], "B1,2,3,4", "batched in order")

  -- budget: 3 rings, batch 1, budget 2 -> two messages, one left
  q, sent = newq({ build = frames, batch_size = 1, budget = 2 })
  for k = 1, 3 do q:put(k, { k }) end
  t.eq(q:flush(), 2, "budget respected")
  t.eq(q:pending(), 1, "one ring still pending")
  t.eq(q:flush(), 1, "next flush drains it")

  -- budget with batching: 10 rings, batch 7, budget 1 -> 7 now, 3 later
  q, sent = newq({ build = frames, batch_size = 7, budget = 1 })
  for k = 1, 10 do q:put(k, { k }) end
  t.eq(q:flush(), 1, "one message per flush at budget 1")
  t.eq(q:pending(), 3, "three rings left")
  t.eq(sent[1], "B1,2,3,4,5,6,7", "first batch is full")

  -- config messages go first
  q, sent = newq({ build = frames, budget = 3 })
  q:put(1, { 1 })
  q:put_cfg({ "C1" })
  q:put_cfg({ "C2" })
  t.eq(q:cfg_pending(), 2, "two config messages buffered")
  q:flush()
  t.eq(sent[1][1], "C1", "config first")
  t.eq(sent[2][1], "C2", "config second")
  t.eq(sent[3], "B1", "ring traffic after config")

  -- reset forgets what was sent, so the next put is queued again
  q, sent = newq({ build = frames })
  q:put(1, { 1 })
  q:flush()
  q:reset()
  t.eq(q:pending(), 0, "reset clears pending")
  t.eq(q:put(1, { 1 }), true, "after reset the value is sent again")

  -- budget can change at runtime
  q:set_budget(5)
  t.eq(q.budget, 5, "set_budget")
  q:set_budget(0)
  t.eq(q.budget, 5, "budget 0 ignored")

  -- steady state allocates nothing ----------------------------------------
  -- A ring frame is always 11 levels; here the builder writes into a buffer it owns, as
  -- mod.lua does. After the first pass (which allocates the per-key tables) the heap must
  -- not grow: that is the whole point of the stable buffers.
  do
    local msg = {}
    for i = 1, 20 do msg[i] = 0 end
    local sendn = 0
    q = oq.new({
      batch_size = 7,
      send = function() sendn = sendn + 1 end,
      build = function(keys, vals, n)
        local pos = 7
        for j = 1, n do
          msg[pos] = 3
          msg[pos + 1] = keys[j]
          local v = vals[j]
          for t = 1, 11 do msg[pos + 1 + t] = v[t] end
          pos = pos + 13
        end
        return msg
      end,
    })
    local frame = {}
    for i = 1, 11 do frame[i] = 0 end
    local function spin(iters)
      for it = 1, iters do
        for k = 1, 16 do
          frame[1] = it % 128
          frame[6] = k
          q:put(k, frame)
        end
        q:flush()
      end
    end
    spin(200) -- warm up: allocates the 16 stable tables and nothing else
    collectgarbage("collect")
    local before = collectgarbage("count")
    spin(2000)
    local after = collectgarbage("count")
    local grew = after - before
    t.ok(grew < 8, string.format("2000 ticks x 16 rings grew the heap %.2f KB (< 8)", grew))
    t.ok(sendn > 2000, "and it did send (" .. sendn .. " messages)")
    t.eq(q:pending(), 0, "everything drained")
  end

  -- the same value sent twice in a row is not sent again (static content) --
  do
    local n = 0
    q = oq.new({ send = function() n = n + 1 end, build = function() return { 1 } end })
    local v = { 5, 5, 5 }
    t.eq(q:put(3, v), true, "first")
    q:flush()
    local m = n
    for _ = 1, 100 do q:put(3, v) end
    t.eq(q:flush(), 0, "100 identical puts after the send -> nothing to do")
    t.eq(n, m, "no message left the queue")
  end

  -- shrinking array values keep their own length (no stale tail) ----------
  do
    local q2, sent = newq({ build = function(keys, vals, nn) return { nn } end })
    q2:put(1, { 1, 2, 3 })
    q2:flush()
    t.eq(q2:put(1, { 1, 2 }), true, "a shorter array is a change")
    q2:flush()
    t.eq(q2:put(1, { 1, 2 }), false, "and is then deduplicated")
    t.eq(q2:put(1, { 1, 2, 3 }), true, "growing back is a change too")
    q2:flush()
    t.eq(#sent, 3, "three messages in total")
  end
end
