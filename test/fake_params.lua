-- test/fake_params.lua
-- The slice of norns' ParamSet that lib/mod_params uses, with the two behaviours that
-- actually bite in the real thing (lua/core/paramset.lua):
--   * reading an id that is not there RAISES ("invalid paramset index"), which is the
--     spam some mods print at boot when they call params:get() before adding their params;
--   * set(id, v, silent) runs the action only when silent is not true, and clamping
--     happens inside the parameter, after the action has been called.

local P = {}
P.__index = P

function P.new()
  return setmetatable({ params = {}, order = {}, lookup = {}, groups = {}, collisions = 0 }, P)
end

function P:add_group(name, n)
  if self.lookup[name] ~= nil then self.collisions = self.collisions + 1 end
  self.groups[#self.groups + 1] = { name = name, n = n }
  self.lookup[name] = #self.order + 1
  self.order[#self.order + 1] = name
  self.params[name] = { id = name, name = name, t = 7, n = n, value = n }
end

local function clamp(p, v)
  if p.t == 2 then -- option
    v = math.floor(tonumber(v) or 1)
    if v < 1 then v = 1 elseif v > #p.options then v = #p.options end
    return v
  elseif p.t == 1 then -- number
    v = tonumber(v) or p.default
    if v < p.min then v = p.min elseif v > p.max then v = p.max end
    return v
  end
  return v
end

function P:add(args)
  local id = args.id
  if id == nil then return nil end
  if self.lookup[id] ~= nil then
    self.collisions = self.collisions + 1
    return nil
  end
  local t = 6 -- trigger
  if args.type == "number" then t = 1 elseif args.type == "option" then t = 2 end
  local p = { id = id, name = args.name or id, t = t, min = args.min, max = args.max,
              options = args.options, default = args.default, action = args.action,
              formatter = args.formatter, value = args.default }
  -- the real parameters are objects with :get(); formatters, psets and the menu rely on it
  p.get = function(self) return self.value end
  if t == 2 and p.value == nil then p.value = 1 end
  self.params[id] = p
  self.order[#self.order + 1] = id
  self.lookup[id] = #self.order
  return p
end

function P:add_option(id, name, options, default)
  return self:add{ type = "option", id = id, name = name, options = options, default = default }
end

function P:lookup_param(id)
  local p = self.params[id]
  if not p then error("invalid paramset index: " .. tostring(id), 0) end
  return p
end

function P:set(id, v, silent)
  local p = self:lookup_param(id)
  -- real norns: the value is stored first and the action runs after (Number:set ->
  -- self.value = c, then bang()), and only when the value actually changed. A trigger has no
  -- value at all: the action IS the parameter.
  if p.t == 6 then
    if silent ~= true and p.action then p.action(v) end
    p.value = v
    return p.value
  end
  local c = clamp(p, v)
  if p.value ~= c then
    p.value = c
    if silent ~= true and p.action then p.action(c) end
  end
  return p.value
end

function P:get(id)
  local p = self:lookup_param(id)
  if p.t == 2 then return p.options and p.options[p.value] end
  if p.t == 6 then return p.value end
  return p.value
end

function P:get_raw(id) return self:get(id) end

-- what the menu prints. Real norns passes the PARAMETER to a number's formatter
-- (lua/core/params/number.lua: `return self.formatter(self)`) and the option label for an
-- option; a formatter that expects the bare value therefore dies on hardware but not in a
-- fake that calls it with the value -- which is exactly what happened once.
function P:string(id)
  local p = self:lookup_param(id)
  if p.t == 2 then return p.options and p.options[p.value] end
  if p.formatter then return p.formatter(p) end
  return p.value
end

function P:set_action(id, fn)
  self:lookup_param(id).action = fn
end

function P:delta(id, d)
  local p = self:lookup_param(id)
  return self:set(id, (tonumber(p.value) or 0) + d)
end

function P:bang() end

-- what script.clear() does to the whole set (lua/core/script.lua:108)
function P:clear()
  self.params = {}
  self.order = {}
  self.lookup = {}
  self.groups = {}
end

function P:count() return #self.order end

return P
