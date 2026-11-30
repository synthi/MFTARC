-- lib/mft_proto.lua
-- PURE. Midi Fighter Twister native mode protocol v2 + the private ring-frame block.
-- Every constant is hardcoded on purpose: the mod never auto-detects firmware or protocol.
-- Sources: doc/NativeMode.md + src/native_mode.c of the DJTT repo branch `setup-mode`
-- (quoted in BRIEF.md section 2) and BRIEF_FIRMWARE.md section 3 for the ring frames.

local M = {}

M.HEADER = { 0xF0, 0x00, 0x01, 0x79, 0x06 }
M.CONFIG_SUB = 0x01 -- H 01 <blocks> F7
M.RING_SUB = 0x03   -- private firmware: 03 ii l1..l11

-- Input arrives on the system channel (default 4 in the utility => status 0xB3).
M.SYSTEM_CHANNEL = 3 -- 0-based
M.SYSTEM_STATUS = 0xB3

M.CC_TWIST = 64 -- 64+i twist, delta = value - 64
M.CC_PRESS = 80 -- 80+i press, 127 down / 0 up
M.CC_SIDE = 96  -- 96+j side buttons
M.N_KNOBS = 16
M.N_SIDES = 6
M.N_RING_LEDS = 11

M.MAX_BLOCKS = 20      -- 100 bytes; the SysEx buffer is 127
M.MAX_RING_BLOCKS = 7  -- 13 bytes each: 6 + 91 + 1 = 98

local function new_config()
  local m = {}
  for i = 1, #M.HEADER do m[i] = M.HEADER[i] end
  m[#m + 1] = M.CONFIG_SUB
  return m
end

local function simple(bytes)
  local m = {}
  for i = 1, #M.HEADER do m[i] = M.HEADER[i] end
  for i = 1, #bytes do m[#m + 1] = bytes[i] end
  m[#m + 1] = 0xF7
  return m
end

-- H 00 01 F7 : take over the display. Resets every native setting to its default.
function M.enter() return simple({ 0x00, 0x01 }) end

-- H 00 00 F7 : give the display back to the banks. Always send this on exit.
function M.leave() return simple({ 0x00, 0x00 }) end

-- 00 ii tt dd cc : indicator type (0 dot, 1 bar, 2 blended bar, 3 spread),
-- detent on/off, detent colour 0 red .. 127 blue.
function M.block_indicator(i, tt, detent, colour)
  return { 0x00, i, tt or 0, detent or 0, colour or 0 }
end

-- 01 ii rr gg bb : switch RGB, 0..127 per channel.
function M.block_rgb(i, r, g, b)
  return { 0x01, i, r or 0, g or 0, b or 0 }
end

-- 02 ii mm 00 ss : mm 0 raw / 1 velocity sensitive, 4th byte reserved (must be 0),
-- ss max step 0..17 (0 = firmware default 17).
function M.block_input_mode(i, mode, step)
  return { 0x02, i, mode or 0, 0x00, step or 0 }
end

-- 03 ii l1..l11 : per-LED levels 0..127, LED 1 = ring minimum, LED 6 = 12 o'clock.
function M.block_ring_frame(i, levels)
  local b = { M.RING_SUB, i }
  for k = 1, M.N_RING_LEDS do b[#b + 1] = levels[k] or 0 end
  return b
end

-- Concatenate blocks into as few SysEx messages as possible (<= max_blocks per message).
-- Returns an array of byte arrays. An invalid block aborts the rest of its message,
-- so a caller that builds blocks lazily must not mix valid and invalid ones.
function M.config(blocks, max_blocks)
  if not blocks or #blocks == 0 then return {} end
  max_blocks = max_blocks or M.MAX_BLOCKS
  if max_blocks < 1 then max_blocks = 1 end
  local out = {}
  local cur, n = new_config(), 0
  for _, b in ipairs(blocks) do
    if n >= max_blocks then
      cur[#cur + 1] = 0xF7
      out[#out + 1] = cur
      cur, n = new_config(), 0
    end
    for j = 1, #b do cur[#cur + 1] = b[j] end
    n = n + 1
  end
  cur[#cur + 1] = 0xF7
  out[#out + 1] = cur
  return out
end

-- Ring position CC (system channel). Clears the ring's raw-frame bit in the firmware.
function M.position(i, pos, channel)
  if pos < 0 then pos = 0 elseif pos > 127 then pos = 127 end
  return { 0xB0 | (channel or M.SYSTEM_CHANNEL), M.CC_TWIST + i, pos }
end

------------------------------------------------------------------------ preallocated
-- The output tick must not allocate. These build into a buffer allocated once.
--
-- Layout of a ring-frame message with n blocks (13 bytes each):
--   F0 00 01 79 06 | 01 | (03 ii l1..l11)*n | F7      = 7 + 13*n bytes
-- and `M.config({M.block_ring_frame(...)})` produces exactly the same bytes (there is a
-- test that compares them for every n). Bytes are copied by _norns.midi_send before it
-- returns (weaver.cc malloc + memcpy), so the same buffer can be reused right after.

function M.ring_msg_size(n) return 7 + 13 * n end

function M.new_ring_msg(n)
  if n > M.MAX_RING_BLOCKS then n = M.MAX_RING_BLOCKS end
  local buf = {}
  for i = 1, 5 do buf[i] = M.HEADER[i] end
  buf[6] = M.CONFIG_SUB
  for j = 0, n - 1 do
    local base = 7 + 13 * j
    buf[base] = M.RING_SUB
    buf[base + 1] = 0
    for t = 2, 12 do buf[base + t] = 0 end
  end
  buf[7 + 13 * n] = 0xF7
  return buf
end

-- Fill `buf` (from new_ring_msg(#keys)) with n ring frames. vals[j] holds the 11 levels.
-- Allocation free: reuse the same buf every tick.
function M.ring_msg_into(buf, keys, vals, n)
  for j = 1, n do
    local base = 13 * j - 6 -- 7 + 13*(j-1)
    buf[base] = M.RING_SUB
    buf[base + 1] = keys[j]
    local v = vals[j]
    for t = 1, M.N_RING_LEDS do buf[base + 1 + t] = v[t] or 0 end
  end
  return buf
end

-- Position CC into a 3 byte buffer, allocation free.
function M.position_into(buf, i, pos, channel)
  buf[1] = 0xB0 | (channel or M.SYSTEM_CHANNEL)
  buf[2] = M.CC_TWIST + i
  if pos < 0 then pos = 0 elseif pos > 127 then pos = 127 end
  buf[3] = pos
  return buf
end

-- Decode one incoming message into an existing table (no allocation).
-- ev = { kind = "twist"|"press"|"side", index = 0.., value = .., raw = d2 }
function M.decode_into(ev, status, d1, d2)
  if status ~= M.SYSTEM_STATUS or not d1 or not d2 then return false end
  local kind, index, value
  if d1 >= M.CC_TWIST and d1 < M.CC_TWIST + M.N_KNOBS then
    kind, index, value = "twist", d1 - M.CC_TWIST, d2 - 64
  elseif d1 >= M.CC_PRESS and d1 < M.CC_PRESS + M.N_KNOBS then
    kind, index, value = "press", d1 - M.CC_PRESS, d2
  elseif d1 >= M.CC_SIDE and d1 < M.CC_SIDE + M.N_SIDES then
    kind, index, value = "side", d1 - M.CC_SIDE, d2
  else
    return false
  end
  ev.kind, ev.index, ev.value, ev.raw = kind, index, value, d2
  return true
end

function M.decode(status, d1, d2)
  local ev = {}
  if M.decode_into(ev, status, d1, d2) then return ev end
  return nil
end

return M
