-- test/out_queue_spec.lua -- dirty tracking, priority, budget, superseding.

local oq = require("out_queue")

local function newq(opts)
  local sent = {}
  opts = opts or {}
  opts.send = function(bytes) sent[#sent + 1] = bytes end
  local q = oq.new(opts)
  return q, sent
end

local function frames(entries)
  local keys = {}
  for i = 1, #entries do keys[i] = entries[i].key end
  return "B" .. table.concat(keys, ",")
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
end
