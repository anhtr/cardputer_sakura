-- RAW: samples and codec registers as they are.

local P = { title = "RAW", foot = "SPC hold|ENT log", every = 250 }

local REGS = {
  { 0x14, function(v) return string.format("mic input, amp +%d dB", (v & 15) * 3) end },
  { 0x16, function(v) return string.format("scale +%d dB", (v & 7) * 6) end },
  { 0x17, function(v) return string.format("volume %+.1f dB", (v - 191) / 2) end },
  { 0x18, function(v) return "auto gain " .. onOff(v & 128 > 0) .. ", gate " .. onOff(v & 64 > 0) end },
  { 0x19, function(v) return string.format("auto %.1f to %.1f dB", AUTO_DB[(v & 15) + 1], AUTO_DB[(v >> 4) + 1]) end },
  { 0x1C, function(v) return "low cut " .. onOff(v & 32 > 0) .. ", EQ " .. onOff(v & 64 == 0) end },
}

function P.draw()
  text(2, 12, "SAMPLES, 16 bit", C.lgrey)
  text(184, 12, "newest 24", C.grey)
  local w = mic.wave(24)
  if w then
    for k = 0, 23 do
      local v = string.unpack("<i2", w, 2 * k + 1)
      text(2 + k % 6 * 40, 22 + k // 6 * 9, string.format("%6d", v), math.abs(v) >= 32700 and C.red or C.white)
    end
  else
    text(2, 34, st.state == "paused" and "microphone off" or "none yet", C.orange)
  end
  rule(58)
  local r, err = mic.registers(0x0E, 15)
  if not r then text(2, 70, "registers: " .. tostring(err), C.red); return end
  local function reg(a) return r:byte(a - 0x0D) end
  for k, d in ipairs(REGS) do
    local y, v = 52 + k * 9, reg(d[1])
    text(2, y, string.format("%02X", d[1]), C.yellow)
    text(20, y, string.format("%02X", v), C.white)
    text(40, y, d[2](v), C.lgrey)
  end
  local x = text(2, 115, string.format("0E %02X  0F %02X  1A %02X  1B %02X", reg(0x0E), reg(0x0F), reg(0x1A), reg(0x1B)), C.grey)
  pair(x + 10, 115, "LOST", tostring(st.lost or 0), (st.lost or 0) > 0 and C.orange or C.white)
end

return P
