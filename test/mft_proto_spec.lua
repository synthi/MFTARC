-- test/mft_proto_spec.lua -- exact byte strings from BRIEF.md section 2 / BRIEF_FIRMWARE.md 3.

local p = require("mft_proto")

local function str(bytes)
  local s = {}
  for i = 1, #bytes do s[i] = string.format("%02X", bytes[i]) end
  return table.concat(s, " ")
end

return function()
  -- enter / leave
  t.eq(str(p.enter()), "F0 00 01 79 06 00 01 F7", "enter native mode")
  t.eq(str(p.leave()), "F0 00 01 79 06 00 00 F7", "leave native mode")

  -- single blocks
  t.eq(str(p.block_indicator(0, 0, 0, 64)), "00 00 00 00 40", "indicator block")
  t.eq(str(p.block_indicator(15, 3, 1, 127)), "00 0F 03 01 7F", "indicator spread+detent")
  t.eq(str(p.block_rgb(3, 127, 0, 64)), "01 03 7F 00 40", "rgb block")
  t.eq(str(p.block_input_mode(5, 1, 3)), "02 05 01 00 03", "input mode, reserved byte 0")

  local lv = {}
  for k = 1, 11 do lv[k] = k end
  local rf = p.block_ring_frame(2, lv)
  t.eq(#rf, 13, "ring frame is 13 bytes")
  t.eq(str(rf), "03 02 01 02 03 04 05 06 07 08 09 0A 0B", "ring frame block")

  -- config batching
  local blocks = { p.block_indicator(0, 0, 0, 0), p.block_rgb(0, 10, 20, 30) }
  local msgs = p.config(blocks)
  t.eq(#msgs, 1, "two blocks fit in one message")
  t.eq(str(msgs[1]), "F0 00 01 79 06 01 00 00 00 00 00 01 00 0A 14 1E F7",
    "config message bytes")
  t.eq(#p.config({}), 0, "no blocks, no message")

  -- 25 indicator blocks -> 20 + 5
  local many = {}
  for i = 0, 24 do many[#many + 1] = p.block_indicator(i % 16, 0, 0, 0) end
  msgs = p.config(many)
  t.eq(#msgs, 2, "25 blocks split in two messages")
  t.eq(#msgs[1], 6 + 20 * 5 + 1, "first message has 20 blocks")
  t.eq(#msgs[2], 6 + 5 * 5 + 1, "second message has 5 blocks")
  t.eq(msgs[1][#msgs[1]], 0xF7, "first message terminated")
  t.eq(msgs[2][#msgs[2]], 0xF7, "second message terminated")
  t.ok(#msgs[1] <= 127 and #msgs[2] <= 127, "messages fit the SysEx buffer")

  -- 8 ring frames -> 7 + 1 (13 bytes each)
  local frames = {}
  for i = 0, 7 do frames[#frames + 1] = p.block_ring_frame(i, lv) end
  msgs = p.config(frames, p.MAX_RING_BLOCKS)
  t.eq(#msgs, 2, "8 ring frames split 7 + 1")
  t.eq(#msgs[1], 6 + 7 * 13 + 1, "7 ring blocks per message")
  t.ok(#msgs[1] <= 127, "ring frame message fits")

  -- ring position CC
  t.eq(str(p.position(0, 100)), "B3 40 64", "position CC, system channel")
  t.eq(str(p.position(15, 200)), "B3 4F 7F", "position clamps to 127")
  t.eq(str(p.position(4, 0)), "B3 44 00", "position 0 = ring off")
  t.eq(p.SYSTEM_STATUS, 0xB3, "system status byte")

  -- decoding
  local ev = p.decode(0xB3, 64, 66)
  t.eq(ev.kind, "twist", "twist kind")
  t.eq(ev.index, 0, "twist index")
  t.eq(ev.value, 2, "twist delta = value - 64")
  ev = p.decode(0xB3, 79, 60)
  t.eq(ev.index, 15, "last knob twist")
  t.eq(ev.value, -4, "negative twist delta")
  ev = p.decode(0xB3, 80, 127)
  t.eq(ev.kind, "press", "press kind")
  t.eq(ev.value, 127, "press down")
  ev = p.decode(0xB3, 95, 0)
  t.eq(ev.index, 15, "last knob press")
  ev = p.decode(0xB3, 101, 127)
  t.eq(ev.kind, "side", "side kind")
  t.eq(ev.index, 5, "right column bottom side button")
  t.eq(p.decode(0xB3, 102, 127), nil, "no CC beyond the side buttons")
  t.eq(p.decode(0xB3, 63, 0), nil, "CC below the twist range ignored")
  t.eq(p.decode(0xB4, 64, 66), nil, "other channels ignored")
  t.eq(p.decode(0xE3, 64, 66), nil, "non CC status ignored")

  -- decode_into reuses the table
  local e = {}
  t.eq(p.decode_into(e, 0xB3, 65, 63), true, "decode_into ok")
  t.eq(e.kind .. ":" .. e.index .. ":" .. e.value, "twist:1:-1", "decode_into fields")
  t.eq(p.decode_into(e, 0xB3, 63, 64), false, "decode_into rejects, keeps table")
end
