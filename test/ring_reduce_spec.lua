-- test/ring_reduce_spec.lua -- 64 cells -> position CC, for the stock-firmware path.

local r = require("ring_reduce")

local function cells(list)
  local f = {}
  for i = 1, 64 do f[i] = 0 end
  for _, pos in ipairs(list) do f[pos] = 15 end
  return f
end

local function range(a, b, v)
  local f = {}
  for i = 1, 64 do f[i] = 0 end
  for i = a, b do f[i] = v or 15 end
  return f
end

return function()
  local out = r.reduce(cells({}))
  t.eq(out.pos, 0, "empty -> pos 0")
  t.eq(out.peak, 0, "empty -> peak 0")
  t.eq(out.style, r.STYLE_DOT, "empty -> dot style")

  -- full ring: a bar of 64 cells
  out = r.reduce(range(1, 64))
  t.eq(out.pos, 127, "full -> pos 127")
  t.eq(out.style, r.STYLE_BLENDED, "full -> blended bar")

  -- bar anchored at the origin
  out = r.reduce(range(1, 16))
  t.eq(out.style, r.STYLE_BLENDED, "run from cell 1 -> bar")
  t.eq(out.pos, 32, "16/64 of the ring -> pos 32")
  t.eq(out.len, 16, "bar length reported")

  out = r.reduce(cells({ 1 }))
  t.eq(out.style, r.STYLE_BLENDED, "single cell at the origin is a bar of 1")
  t.eq(out.pos, 2, "bar of 1 -> pos 2")

  -- a run that does not start at the origin is a dot, not a bar
  out = r.reduce(range(9, 16))
  t.eq(out.style, r.STYLE_DOT, "offset run -> dot")
  t.eq(out.pos, 24, "centroid of cells 9..16 -> pos 24")

  -- single cells
  out = r.reduce(cells({ 6 }))
  t.eq(out.pos, 11, "cell 6 -> pos 11")
  out = r.reduce(cells({ 1 }))
  t.eq(out.pos, 2, "cell 1 -> pos 2")
  out = r.reduce(cells({ 64 }))
  t.eq(out.pos, 126, "cell 64 -> pos 126")

  -- wrap-around centroid: cells 63 + 1 must sit near the origin, not at the middle
  local w = r.reduce(cells({ 63, 1 }))
  t.ok(w.pos >= 124 or w.pos <= 3, "centroid across the wrap stays near 0")

  -- offset rotates, span rescales
  out = r.reduce(cells({ 6 }), { offset = 8 })
  t.eq(out.pos, 27, "offset 8 shifts the dot")
  out = r.reduce(cells({ 17 }), { span = 32 })
  t.eq(out.pos, 65, "span 32 maps half a ring onto the full range")

  -- peak and its normalised form
  local f = cells({ 1 })
  f[1] = 9
  out = r.reduce(f)
  t.eq(out.peak, 9, "peak is the max level")
  t.near(out.peak01, 0.6, 1e-9, "peak01 for the RGB brightness")

  -- levels are weighted, not just binary
  local g = {}
  for i = 1, 64 do g[i] = 0 end
  g[10] = 15
  g[20] = 5
  local both = r.reduce(g).pos
  local only20 = r.reduce(cells({ 20 })).pos
  local only10 = r.reduce(cells({ 10 })).pos
  t.ok(only10 < both and both < only20, "the dim cell pulls the dot towards cell 20")
  t.ok(math.abs(both - only10) < math.abs(only20 - both), "the bright cell dominates")

  -- the table can be reused
  local o = {}
  r.reduce(cells({ 6 }), nil, o)
  t.eq(o.pos, 11, "output table reused")
end
