-- test/run.lua
-- Host test runner, no dependencies. Run from the repo root:
--     ~/.local/bin/lua test/run.lua
-- Each file in test/*_spec.lua returns a function and uses the global `t`.

package.path = "lib/?.lua;test/?.lua;" .. package.path

local SPECS = {
  "led_curve_spec",
  "ring_render_spec",
  "render_fx_spec",
  "mft_proto_spec",
  "arc_map_spec",
  "arc_frame_spec",
  "ring_reduce_spec",
  "out_queue_spec",
  "config_spec",
  "mod_spec",
  "mod_live_spec",
  "mod_params_spec",
  "script_spec",
}

local passed, failed = 0, 0
local current = "?"

local function fail(msg)
  failed = failed + 1
  io.write(string.format("  FAIL  %s: %s\n", current, msg))
end

t = {}

function t.ok(cond, msg)
  if cond then passed = passed + 1 else fail(msg or "expected truthy") end
end

function t.eq(got, want, msg)
  if got == want then
    passed = passed + 1
  else
    fail(string.format("%s: got %s, want %s", msg or "eq",
      tostring(got), tostring(want)))
  end
end

function t.near(got, want, tol, msg)
  tol = tol or 1e-9
  if type(got) == "number" and math.abs(got - want) <= tol then
    passed = passed + 1
  else
    fail(string.format("%s: got %s, want %s +-%s", msg or "near",
      tostring(got), tostring(want), tostring(tol)))
  end
end

for _, name in ipairs(SPECS) do
  current = name
  io.write("== " .. name .. "\n")
  local ok, spec = pcall(require, name)
  if not ok then
    fail("cannot load: " .. tostring(spec))
  else
    local ran, err = pcall(spec)
    if not ran then fail("error: " .. tostring(err)) end
  end
end

io.write(string.format("\n%d passed, %d failed\n", passed, failed))
os.exit(failed == 0 and 0 or 1)
