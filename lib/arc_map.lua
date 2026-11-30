-- lib/arc_map.lua
-- PURE. Knob index <-> (virtual arc, ring) mapping and delta scaling.
--
-- Physical layout: 4 rows x 4 columns, knob index i = 0..15 row by row, row 0 on top
-- (that is the firmware's own numbering: "ii = knob index 0..15, row by row").
-- One row = one virtual arc (4 rings), so arc 1..4 = rows top to bottom and the ring
-- number inside the arc is the column (left to right).
--
-- The stock firmware already gives +-1 per detent in raw mode, and up to 17 (or 34 with
-- the multiplier) in velocity mode, so nothing here assumes +-1: the magnitude is used
-- as-is and scaled.

local M = {}

M.ROWS = 4
M.COLS = 4

function M.row(i) return math.floor((i - i % M.COLS) / M.COLS) end
function M.col(i) return i % M.COLS end
function M.arc(i) return M.row(i) + 1 end
function M.ring(i) return M.col(i) + 1 end
function M.knob(row, col) return row * M.COLS + col end

-- Rows and virtual arcs are the same set, walked from an anchor: arc 1 is row `primary`
-- (1..4, top to bottom) and the rest follow it in direction `dir` (+1 = next row down,
-- -1 = next row up), wrapping at the edge. primary = 1 with dir = 1 is the identity.
-- The default (primary_row = 4, row_dir = "up") puts arc 1 on the bottom row and arc 4 on
-- the top: rows read bottom-to-top as arcs 1..4, with no jump in the middle, which is what
-- a player holding the panel by the bottom row expects.
function M.row_for_arc(primary, d, dir)
  primary = primary or 1
  d = d or 1
  if dir == nil then dir = 1 elseif dir < 0 then dir = -1 else dir = 1 end
  return (primary - 1 + (d - 1) * dir) % M.ROWS + 1
end

function M.arc_for_row(primary, row, dir)
  primary = primary or 1
  if dir == nil then dir = 1 elseif dir < 0 then dir = -1 else dir = 1 end
  return ((row - primary) * dir) % M.ROWS + 1
end

-- knob index 0..15 -> virtual arc, ring (the inverse of the layout above)
function M.arc_ring(primary, i, dir)
  return M.arc_for_row(primary, M.row(i) + 1, dir), M.col(i) + 1
end

-- "+1"/"down" -> 1, "-1"/"up" -> -1: config stores a word, the maps want a number
function M.dir_value(dir)
  if dir == -1 or dir == "up" or dir == "Up" or dir == "UP" then return -1 end
  return 1
end

M.defaults = {
  scale = 8,        -- arc delta per detent
  accel = true,     -- faster turns move further
  accel_gain = 0.5, -- extra factor per extra tick: |d|=2 -> x1.5, |d|=3 -> x2
  max = 1024,       -- absolute cap on one delta
}

-- d = raw delta (can be -34..34, never assume +-1), opts as in M.defaults.
-- Integer output, zero only for zero input (unless scale == 0 and accel is off).
function M.scale_delta(d, opts)
  opts = opts or M.defaults
  if not d or d ~= d or d == 0 then return 0 end
  local scale = opts.scale
  if scale == nil then scale = M.defaults.scale end
  local cap = opts.max or M.defaults.max
  local n = d < 0 and -d or d
  local accel = opts.accel
  if accel == nil then accel = M.defaults.accel end
  local gain = opts.accel_gain or M.defaults.accel_gain
  local factor = 1
  if accel and n > 1 then factor = 1 + gain * (n - 1) end
  local out = math.floor(n * scale * factor + 0.5)
  if out > cap then out = cap end
  if out == 0 and scale ~= 0 then out = 1 end
  if d < 0 then out = -out end
  return out
end

-- Velocity mode: the firmware's own acceleration is already in |d|, so only cap it.
function M.velocity_step(d, max_step)
  max_step = max_step or 34
  if not d or d ~= d then return 0 end
  if d > max_step then return max_step end
  if d < -max_step then return -max_step end
  return d
end

-- Default per-ring output config, keyed by ring 1..4.
function M.default_rings()
  local r = {}
  for k = 1, M.COLS do
    r[k] = { map = "compress", seam = "south", gamma = 2.0, gain = 1.0 }
  end
  return r
end

return M
