-- lib/mod_params.lua
-- The mod's settings, as parameters in PARAMETERS > "MOD - MFT ARC".
--
-- Why parameters and not a mod menu: norns keeps exactly one parameter set for the running
-- script (`params`), and the menus already know how to scroll, map to MIDI, save to a pset
-- and restore. A mod menu would have to reimplement all of that for a page you can only
-- reach from SYSTEM > MODS.
--
-- The catch, straight from the source: `script.clear()` calls `params:clear()`
-- (lua/core/script.lua:108), which empties the parameter set, so every parameter a mod adds
-- is gone on the next script change and has to be added again. build() is idempotent and is
-- called both at load and from the script_post_init re-arm. The other catch: reading a
-- parameter that does not exist RAISES (`lookup_param` errors, lua/core/paramset.lua:491) --
-- that is the "invalid paramset index" spam some mods print at boot -- so nothing here ever
-- touches params:get without checking `params.lookup[id]` first.
--
-- No state lives here: the parameters are a view of st.cfg, actions write st.cfg through
-- st.set_field(), and sync() pushes the sanitised values back so the menu never shows a
-- number the mod then clamps behind its back.

local cfgmod = require("config")

local P = {}

P.GROUP = "MOD - MFT ARC"
P.PREFIX = "mft_arc_"

-- opt: { id, name, field } plus
--   type = "number": min, max, mul (cfg = value * mul), fmt (string.format pattern)
--   type = "option": options (list of strings); bit = true when the cfg field is a boolean
local SPECS = {
  { id = "row",       name = "arc 1 on row",  type = "number", min = 1, max = 4, field = "primary_row" },
  { id = "dir",       name = "next arc goes", type = "option", options = { "up", "down" }, field = "row_dir" },
  { id = "color1",    name = "arc 1 colour",    type = "option", options = cfgmod.palette_names_off, field = "arc_color_1" },
  { id = "color2",    name = "arc 2 colour",    type = "option", options = cfgmod.palette_names_off, field = "arc_color_2" },
  { id = "color3",    name = "arc 3 colour",    type = "option", options = cfgmod.palette_names_off, field = "arc_color_3" },
  { id = "color4",    name = "arc 4 colour",    type = "option", options = cfgmod.palette_names_off, field = "arc_color_4" },
  { id = "level1",    name = "arc 1 led brightness", type = "number", min = 0, max = 127, field = "arc_level_1" },
  { id = "level2",    name = "arc 2 led brightness", type = "number", min = 0, max = 127, field = "arc_level_2" },
  { id = "level3",    name = "arc 3 led brightness", type = "number", min = 0, max = 127, field = "arc_level_3" },
  { id = "level4",    name = "arc 4 led brightness", type = "number", min = 0, max = 127, field = "arc_level_4" },
  { id = "scale",     name = "knob step",     type = "number", min = 1, max = 64, field = "scale" },
  { id = "accel",     name = "acceleration",  type = "option", options = { "off", "on" }, field = "accel", bit = true },
  { id = "keyfrom",   name = "arc key from",  type = "option",
    options = { "first knob", "second knob", "third knob", "fourth knob",
                "all knobs", "sides" }, field = "key_from" },
  { id = "curve",     name = "led curve",     type = "option",
    options = { "linear", "gamma", "exp", "exp soft", "exp hard", "antilog",
                "anti gamma", "sigmoid", "contrast", "contrast soft", "contrast hard",
                "log" }, field = "curve" },
  { id = "bright",    name = "brightness",    type = "number", min = 2, max = 127, field = "ceiling" },
  { id = "floor",     name = "led floor",     type = "number", min = 0, max = 127, field = "floor" },
  { id = "blank",     name = "blank delay",   type = "number", min = 0, max = 5000, mul = 0.001, field = "blank_delay", fmt = "%d ms" },
  { id = "idle",      name = "keepalive off", type = "number", min = 0, max = 60, field = "idle_minutes", fmt = "%d min" },
  { id = "out",       name = "output mode",   type = "option", options = { "frames", "position" }, field = "out_mode" },
  { id = "kernel",    name = "led kernel",    type = "option", options = { "linear", "cosine" }, field = "kernel" },
  { id = "tail",      name = "comet tail",    type = "number", min = 0, max = 90, field = "tail_deg", fmt = "%d deg" },
  { id = "blur",      name = "blur",          type = "number", min = 0, max = 45, field = "blur_deg", fmt = "%d deg" },
  { id = "attack",    name = "attack",        type = "number", min = 0, max = 500, field = "tau_attack", fmt = "%d ms" },
  { id = "release",   name = "release",       type = "number", min = 0, max = 1000, field = "tau_release", fmt = "%d ms" },
  { id = "dither",    name = "dither",        type = "option", options = { "off", "on" }, field = "dither", bit = true },
}

P.SPECS = SPECS
P.n_params = #SPECS + 3 -- + the three triggers below

-- Option names come from the menu with spaces ("exp soft", "anti gamma") but the config
-- stores the canonical spelling ("exp_soft"). Compare both sides normalised so the round
-- trip menu -> cfg -> menu keeps the option you picked. This was why the curve setting
-- appeared to do nothing: cfg held "exp_soft", no option matched it, and the menu fell
-- back to option 1 ("linear") while the mod kept drawing with the old curve.
local function norm(s) return tostring(s):lower():gsub("%s+", "_") end

local function option_index(spec, value)
  local nv = norm(value)
  for i = 1, #spec.options do
    if norm(spec.options[i]) == nv then return i end
  end
  return nil
end

-- cfg field -> the value the parameter holds
local function to_param(spec, cfg)
  local v = cfg[spec.field]
  if spec.type == "option" then
    if spec.bit then return v and 2 or 1 end -- options are {"off", "on"}
    return option_index(spec, v) or 1
  end
  if spec.mul then v = (tonumber(v) or 0) / spec.mul end
  v = math.floor((tonumber(v) or 0) + 0.5)
  if v < spec.min then v = spec.min elseif v > spec.max then v = spec.max end
  return v
end

-- parameter value -> cfg field
local function from_param(spec, v)
  if spec.type == "option" then
    if spec.bit then return v == 2 or v == "on" end
    return spec.options[v] or spec.options[1]
  end
  if spec.mul then return v * spec.mul end
  return v
end

local function full_id(spec) return P.PREFIX .. spec.id end

P.full_id = full_id

-- True when our group is already in the running parameter set.
function P.present(params)
  if not params or not params.lookup then return false end
  return params.lookup[full_id(SPECS[1])] ~= nil
end

-- Push st.cfg into the parameters without triggering actions (silent), so values the
-- mod clamps (ceiling >= floor, tau limits...) show up as they really are.
function P.sync(st, params)
  if not params or not st or not st.cfg or not params.lookup then return 0 end
  local n = 0
  for i = 1, #SPECS do
    local spec = SPECS[i]
    local id = full_id(spec)
    if params.lookup[id] then
      pcall(function() params:set(id, to_param(spec, st.cfg), true) end)
      n = n + 1
    end
  end
  return n
end

-- Add the group and every parameter. Idempotent: a second call on the same parameter set
-- costs one table lookup and does nothing (params:add would print an ID collision).
function P.build(st, params)
  if not params or not params.add_group then return false end
  if P.present(params) then P.sync(st, params); return true end

  local ok = pcall(function() params:add_group(P.GROUP, P.n_params) end)
  if not ok then return false end

  for i = 1, #SPECS do
    local spec = SPECS[i]
    local id = full_id(spec)
    local value = to_param(spec, st.cfg)
    -- norns calls a number's formatter with the PARAMETER, not the value
    -- (lua/core/params/number.lua: `return self.formatter(self)`), so accept both.
    local fmt = spec.fmt and function(p)
      local v = p
      if type(p) == "table" then
        if type(p.get) == "function" then v = p:get() else v = p.value end
      end
      return string.format(spec.fmt, v)
    end
    local added
    if spec.type == "option" then
      added = pcall(function() params:add_option(id, spec.name, spec.options, value) end)
    else
      added = pcall(function()
        params:add{ type = "number", id = id, name = spec.name,
                    min = spec.min, max = spec.max, default = value, formatter = fmt }
      end)
    end
    if added then
      local field, fixed = spec.field, spec
      pcall(function()
        params:set_action(id, function(v)
          if st.set_field then st.set_field(field, from_param(fixed, v)) end
        end)
      end)
    end
  end

  -- triggers: the only way to act from the menu without a mod page --------
  pcall(function()
    params:add{ type = "trigger", id = P.PREFIX .. "status", name = "+ print status",
                action = function() if st.on_status then st.on_status() end end }
  end)
  pcall(function()
    params:add{ type = "trigger", id = P.PREFIX .. "save", name = "+ save settings",
                action = function() if st.on_save then st.on_save() end end }
  end)
  pcall(function()
    params:add{ type = "trigger", id = P.PREFIX .. "reload", name = "+ reload settings",
                action = function() if st.on_reload then st.on_reload() end end }
  end)
  return true
end

return P

