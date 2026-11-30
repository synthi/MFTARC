-- lib/config.lua
-- PURE apart from the file IO in save/load (the path is always injected, so the host
-- tests use /tmp while norns passes norns.state.data .. "/mft_arc.conf").
-- The file is a single Lua `return { ... }` expression; it is loaded with `load` in an
-- empty environment, so a damaged file can never touch the mod's globals.

local arc_map = require("arc_map")

local M = {}

M.FILENAME = "mft_arc.conf"

local function ring(map, seam, rgb)
  return { map = map, seam = seam, gain = 1.0, offset = 0, span = 64, gamma = 2.0, rgb = rgb,
           fit = { -180, 180 } }
end

M.defaults = {
  version = 2,
  -- input
  scale = 8,
  accel = true,
  accel_gain = 0.5,
  velocity = false,
  key_from = "first", -- "first": only the leftmost knob of a row presses; "any": all 4
  key_n = "one",      -- "one": always key 1 (arc 2025 has one button); "ring": key <ring>
  -- output
  out_mode = "frames", -- "frames" (patched firmware) | "position" (stock firmware)
  budget = 20,         -- messages per flush
  rate_hz = 100,       -- flush rate
  kernel = "linear",   -- cell -> LED split: "linear" | "cosine"
  tail_deg = 0,        -- comet trail behind a moving peak, degrees (0 = off)
  blur_deg = 0,        -- symmetric widening, sigma in degrees (0 = off)
  dither = false,      -- temporal error diffusion per LED (needs >= 60 Hz)
  -- smoothing (milliseconds, independent of the tick rate)
  tau_attack = 15,
  tau_release = 90,
  -- brightness (docs/led-levels.md)
  floor = 0,
  ceiling = 127,
  marker_level = 127,
  moving_level = 78,
  ema = 0, -- legacy per-tick alpha, superseded by tau_attack/tau_release
  -- lifecycle
  blank_delay = 0.25, -- seconds before a cleanup blank is sent (0 = immediately)
  arc_id_base = 200,  -- virtual arc device ids 200..204 (real arcs use small ids)
  -- which physical row each virtual arc draws on: arc 1 on row primary_row, the rest
  -- following it in direction row_dir ("up" or "down"), wrapping at the edge.
  -- Default: arc 1 at the bottom, arc 4 at the top (rows 1..4 read top to bottom).
  primary_row = 4,
  row_dir = "up",
  idle_minutes = 0,   -- stop the keepalive after this much inactivity (0 = never stop)
  match_name = { "twister" }, -- lower-case substrings of the MIDI device name
  -- colour of the 16 rings. "single": one colour everywhere; "arc": one per virtual arc
  -- (row), reusing the four base colours below; "knob": one per column, as the four
  -- base colours are laid out by default. `color` names one entry of palette.
  color_mode = "single",
  color = "white",
  rings = {
    ring("compress", "south", { 127, 48, 0 }),
    ring("compress", "south", { 0, 96, 127 }),
    ring("compress", "south", { 72, 0, 127 }),
    ring("compress", "south", { 96, 96, 0 }),
  },
}

-- Named colours for the menu (one encoder, no RGB triples). Values are the MIDI
-- fighter's 0..127 scale. Anything not in here is rejected by sanitise().
M.palette = {
  white   = { 127, 127, 127 },
  warm    = { 127, 96, 48 },
  amber   = { 127, 72, 0 },
  orange  = { 127, 48, 0 },
  red     = { 127, 0, 0 },
  pink    = { 127, 0, 64 },
  magenta = { 127, 0, 127 },
  purple  = { 72, 0, 127 },
  violet  = { 48, 32, 127 },
  blue    = { 0, 32, 127 },
  cyan    = { 0, 96, 127 },
  ice     = { 64, 112, 127 },
  green   = { 0, 127, 32 },
  lime    = { 96, 127, 0 },
  yellow  = { 127, 110, 0 },
}

M.palette_names = { "white", "warm", "amber", "orange", "red", "pink", "magenta",
                    "purple", "violet", "blue", "cyan", "ice", "green", "lime", "yellow" }

M.color_modes = { "single", "arc", "knob" }

-- Colour (r, g, b) of ring `r` of virtual arc `d`, as a table the caller must not mutate.
-- Modes:
--   single  one colour for the whole panel
--   arc     arc d takes the base colour d (rings[1..4]; by default orange/cyan/purple/yellow)
--   knob    ring r takes the base colour r, so a column has one colour (the old behaviour)
function M.rgb_for(cfg, d, r)
  local mode = cfg.color_mode or "single"
  local pal = M.palette[cfg.color] or M.palette.white
  if mode == "arc" then
    local ring_cfg = cfg.rings[((d - 1) % #cfg.rings) + 1]
    return ring_cfg and ring_cfg.rgb or pal
  elseif mode == "knob" then
    local ring_cfg = cfg.rings[((r - 1) % #cfg.rings) + 1]
    return ring_cfg and ring_cfg.rgb or pal
  end
  return pal
end

-- 4x4 [arc][ring] colour table, built once per config change so the tick never
-- resolves a name or a mode.
function M.rgb_table(cfg)
  local out = {}
  for d = 1, #cfg.rings do
    out[d] = {}
    for r = 1, #cfg.rings do out[d][r] = M.rgb_for(cfg, d, r) end
  end
  return out
end

function M.path(dir)
  if not dir or dir == "" then return M.FILENAME end
  if dir:sub(-1) == "/" then return dir .. M.FILENAME end
  return dir .. "/" .. M.FILENAME
end

-- deep merge: scalars from `over`, tables merged key by key, `base` fills the gaps
function M.merge(base, over)
  local out = {}
  if type(base) == "table" then
    for k, v in pairs(base) do
      if type(v) == "table" then out[k] = M.merge(v, nil) else out[k] = v end
    end
  end
  if type(over) == "table" then
    for k, v in pairs(over) do
      if type(v) == "table" and type(out[k]) == "table" then
        out[k] = M.merge(out[k], v)
      else
        out[k] = v
      end
    end
  end
  return out
end

local function clamp(v, lo, hi, dflt)
  v = tonumber(v)
  if not v or v ~= v then return dflt end
  if v < lo then return lo elseif v > hi then return hi end
  return v
end

-- Keep a loaded config inside the ranges the rest of the mod assumes.
function M.sanitise(cfg, defaults)
  defaults = defaults or M.defaults
  cfg.scale = math.floor(clamp(cfg.scale, 0, 64, defaults.scale))
  cfg.accel_gain = clamp(cfg.accel_gain, 0, 8, defaults.accel_gain)
  cfg.budget = math.floor(clamp(cfg.budget, 1, 300, defaults.budget))
  cfg.rate_hz = math.floor(clamp(cfg.rate_hz, 1, 400, defaults.rate_hz))
  cfg.floor = math.floor(clamp(cfg.floor, 0, 127, defaults.floor))
  cfg.ceiling = math.floor(clamp(cfg.ceiling, 0, 127, defaults.ceiling))
  if cfg.ceiling < cfg.floor then cfg.ceiling = cfg.floor end
  cfg.marker_level = math.floor(clamp(cfg.marker_level, 2, 127, defaults.marker_level))
  cfg.moving_level = math.floor(clamp(cfg.moving_level, 2, cfg.ceiling, defaults.moving_level))
  cfg.ema = clamp(cfg.ema, 0, 1, defaults.ema)
  cfg.kernel = (cfg.kernel == "cosine") and "cosine" or "linear"
  cfg.tail_deg = math.floor(clamp(cfg.tail_deg, 0, 180, defaults.tail_deg))
  cfg.blur_deg = math.floor(clamp(cfg.blur_deg, 0, 90, defaults.blur_deg))
  cfg.tau_attack = clamp(cfg.tau_attack, 0, 2000, defaults.tau_attack)
  cfg.tau_release = clamp(cfg.tau_release, 0, 2000, defaults.tau_release)
  cfg.blank_delay = clamp(cfg.blank_delay, 0, 5, defaults.blank_delay)
  cfg.arc_id_base = math.floor(clamp(cfg.arc_id_base, 100, 60000, defaults.arc_id_base))
  cfg.primary_row = math.floor(clamp(cfg.primary_row, 1, arc_map.ROWS, defaults.primary_row))
  cfg.row_dir = (cfg.row_dir == "down") and "down" or "up"
  if not M.palette[cfg.color] then cfg.color = defaults.color end
  if cfg.color_mode ~= "arc" and cfg.color_mode ~= "knob" then cfg.color_mode = "single" end
  cfg.idle_minutes = math.floor(clamp(cfg.idle_minutes, 0, 1440, defaults.idle_minutes))
  if type(cfg.dither) ~= "boolean" then cfg.dither = defaults.dither end
  cfg.key_from = (cfg.key_from == "any") and "any" or "first"
  cfg.key_n = (cfg.key_n == "ring") and "ring" or "one"
  if type(cfg.match_name) ~= "table" or #cfg.match_name == 0 then
    cfg.match_name = M.merge(defaults.match_name, nil)
  end
  local mn = {}
  for i = 1, #cfg.match_name do
    if type(cfg.match_name[i]) == "string" and cfg.match_name[i] ~= "" then
      mn[#mn + 1] = cfg.match_name[i]:lower()
    end
  end
  if #mn == 0 then mn = { "twister" } end
  cfg.match_name = mn
  if type(cfg.accel) ~= "boolean" then cfg.accel = defaults.accel end
  if type(cfg.velocity) ~= "boolean" then cfg.velocity = defaults.velocity end
  if cfg.out_mode ~= "frames" and cfg.out_mode ~= "position" then
    cfg.out_mode = defaults.out_mode
  end
  if type(cfg.rings) ~= "table" then cfg.rings = M.merge(defaults.rings, nil) end
  local maps = { compress = true, crop = true, fit = true }
  for k = 1, arc_map.COLS do
    local r = cfg.rings[k] or M.merge(defaults.rings[k], nil)
    if not maps[r.map] then r.map = "compress" end
    if type(r.seam) ~= "number" and r.seam ~= "north" and r.seam ~= "south" then
      r.seam = "south"
    end
    r.gain = clamp(r.gain, 0, 8, 1)
    r.gamma = clamp(r.gamma, 0.5, 4, 2)
    r.offset = math.floor(clamp(r.offset, 0, 63, 0))
    r.span = math.floor(clamp(r.span, 1, 64, 64))
    -- fit window: degrees of the arc circle that get stretched over the 270 deg of LEDs
    local fit = r.fit
    if type(fit) ~= "table" then fit = { -180, 180 } end
    local fa = clamp(fit[1], -180, 360, -180)
    local fb = clamp(fit[2], -180, 360, 180)
    if fb - fa < 1 then fa, fb = -180, 180 end
    r.fit = { fa, fb }
    if type(r.rgb) ~= "table" or #r.rgb < 3 then
      r.rgb = M.merge(defaults.rings[k].rgb, nil)
    end
    for c = 1, 3 do r.rgb[c] = math.floor(clamp(r.rgb[c], 0, 127, 0)) end
    cfg.rings[k] = r
  end
  for k = #cfg.rings, arc_map.COLS + 1, -1 do cfg.rings[k] = nil end
  return cfg
end

local function ser(v, ind, buf)
  local tv = type(v)
  if tv == "table" then
    local pad = string.rep("  ", ind + 1)
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    buf[#buf + 1] = "{\n"
    for _, k in ipairs(keys) do
      buf[#buf + 1] = pad
      if type(k) == "string" then
        buf[#buf + 1] = k .. " = "
      else
        buf[#buf + 1] = "[" .. tostring(k) .. "] = "
      end
      ser(v[k], ind + 1, buf)
      buf[#buf + 1] = ",\n"
    end
    buf[#buf + 1] = string.rep("  ", ind) .. "}"
  elseif tv == "string" then
    buf[#buf + 1] = string.format("%q", v)
  elseif tv == "number" or tv == "boolean" then
    buf[#buf + 1] = tostring(v)
  else
    buf[#buf + 1] = "nil"
  end
end

function M.encode(cfg)
  local buf = {}
  ser(cfg, 0, buf)
  return table.concat(buf)
end

function M.save(path, cfg)
  local f, err = io.open(path, "w")
  if not f then return false, err end
  f:write("-- mft_arc config (generated, safe to delete)\nreturn ")
  f:write(M.encode(cfg))
  f:write("\n")
  f:close()
  return true
end

-- Returns cfg, found. A missing or broken file yields the defaults and found = false.
-- A version 1 file predates row_dir and had primary_row = 1 (top row) as its default, so
-- its rows are dropped and the new defaults apply: the file was never edited by hand in
-- that case, and keeping primary_row = 1 would leave arc 1 on the wrong row after the
-- upgrade. Everything else in the file (levels, rings, colours) is kept.
function M.load(path, defaults)
  defaults = defaults or M.defaults
  local fallback = M.sanitise(M.merge(defaults, nil), defaults)
  local f = io.open(path, "r")
  if not f then return fallback, false end
  local txt = f:read("a")
  f:close()
  if not txt then return fallback, false end
  local chunk = load(txt, "@" .. M.FILENAME, "t", {})
  if not chunk then return fallback, false end
  local ok, t = pcall(chunk)
  if not ok or type(t) ~= "table" then return fallback, false end
  local version = tonumber(t.version) or 0
  if version < 2 then
    t.primary_row = nil
    t.row_dir = nil
  end
  t.version = defaults.version
  return M.sanitise(M.merge(defaults, t), defaults), true
end

return M
