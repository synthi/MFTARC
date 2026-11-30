-- lib/ring_reduce.lua
-- PURE. Fallback for the STOCK firmware: 64 cell levels (0..15) -> one ring position
-- (0..127), an indicator style and a peak level. No per-LED control without the patch.
--
-- Rules (BRIEF.md Phase 1):
--   * all cells zero            -> pos 0 (ring off), style dot, peak 0
--   * lit run from cell 1, contiguous up to the last lit cell -> blended bar,
--     pos = round(len/64*127). A run that does NOT start at cell 1 is not a bar.
--   * anything else             -> dot at the level-weighted circular centroid,
--     rotated by `offset` (cells) and mapped through `span` (cells, 64 = full ring)
--   * peak = max level (0..15); peak01 = peak/15 for the RGB brightness
--
-- The centroid uses a vector mean, so a pattern split across the wrap point
-- (cells 63 + 1) gives the correct position instead of the middle of the ring.

local M = {}

M.STYLE_DOT = 0
M.STYLE_BAR = 1
M.STYLE_BLENDED = 2
M.STYLE_SPREAD = 3

M.defaults = {
  n = 64,
  offset = 0, -- cells, added to the centroid before mapping
  span = 64,  -- cells the 0..127 range covers (scaled / paginated rings)
  threshold = 0,
}

local TWO_PI = math.pi * 2

function M.reduce(levels, cfg, out)
  cfg = cfg or M.defaults
  out = out or {}
  local n = cfg.n or M.defaults.n
  local threshold = cfg.threshold or M.defaults.threshold
  local span = cfg.span or M.defaults.span
  if span <= 0 then span = n end
  local offset = cfg.offset or M.defaults.offset

  local peak, first, last = 0, nil, nil
  for i = 1, n do
    local v = levels[i] or 0
    if v > peak then peak = v end
    if v > threshold then
      if not first then first = i end
      last = i
    end
  end

  out.peak = peak
  out.peak01 = peak / 15

  if not first then
    out.pos, out.style, out.len = 0, M.STYLE_DOT, 0
    return out
  end

  -- contiguous run anchored at the ring origin -> blended bar
  if first == 1 then
    local contiguous = true
    for i = 1, last do
      if (levels[i] or 0) <= threshold then
        contiguous = false
        break
      end
    end
    if contiguous then
      local pos = math.floor(last / n * 127 + 0.5)
      out.pos, out.style, out.len = pos, M.STYLE_BLENDED, last
      return out
    end
  end

  -- level-weighted circular centroid
  local sx, sy = 0, 0
  for i = 1, n do
    local v = levels[i] or 0
    if v > threshold then
      local a = (i - 0.5) / n * TWO_PI
      sx = sx + v * math.cos(a)
      sy = sy + v * math.sin(a)
    end
  end
  local ang
  if sx == 0 and sy == 0 then
    ang = 0 -- symmetric pattern, no preferred direction
  else
    ang = math.atan(sy, sx)
    if ang < 0 then ang = ang + TWO_PI end
  end
  local cells = ang / TWO_PI * n
  cells = (cells + offset) % span
  local pos = math.floor(cells / span * 127 + 0.5)
  if pos < 0 then pos = 0 elseif pos > 127 then pos = 127 end
  out.pos, out.style, out.len = pos, M.STYLE_DOT, last - first + 1
  return out
end

return M
