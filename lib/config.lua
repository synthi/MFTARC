-- lib/config.lua
-- PURE apart from the file IO in save/load (the path is always injected, so the host
-- tests use /tmp while norns passes norns.state.data .. "/mft_arc.conf").
-- The file is a single Lua `return { ... }` expression; it is loaded with `load` in an
-- empty environment, so a damaged file can never touch the mod's globals.

local arc_map = require("arc_map")

local M = {}

M.FILENAME = "mft_arc.conf"

local function ring(map, seam, rgb)
  return { map = map, seam = seam, gain = 1.0, offset = 0, span = 64, gamma = 2.0, rgb = rgb }
end

M.defaults = {
  version = 1,
  -- input
  scale = 8,
  accel = true,
  accel_gain = 0.5,
  velocity = false,
  -- output
  out_mode = "frames", -- "frames" (patched firmware) | "position" (stock firmware)
  budget = 20,         -- messages per flush
  rate_hz = 100,       -- flush rate
  -- brightness (docs/led-levels.md)
  floor = 0,
  ceiling = 127,
  marker_level = 127,
  moving_level = 78,
  ema = 0, -- 0 = off, else smoothing alpha per tick
  rings = {
    ring("compress", "south", { 127, 48, 0 }),
    ring("compress", "south", { 0, 96, 127 }),
    ring("compress", "south", { 72, 0, 127 }),
    ring("compress", "south", { 96, 96, 0 }),
  },
}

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
  return M.sanitise(M.merge(defaults, t), defaults), true
end

return M
