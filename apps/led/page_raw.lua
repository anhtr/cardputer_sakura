-- RAW: the 24 bits that go down the wire, and the times that make each one.

local P = { title = "RAW", foot = "\24\25 pick|\27\26 set|ENT log" }

local ROWS = { "t0h", "t0l", "t1h", "t1l" }
local LABELS = { "0 HIGH", "0 LOW", "1 HIGH", "1 LOW" }

function P.enter()
  if cursor < FIRST_TIME or cursor > FIRST_TIME + 3 then cursor = FIRST_TIME end
end

function P.draw()
  local r, g, b = output()
  local x, ones = 3, 0
  for k, v in ipairs { g, r, b } do -- green goes first
    local color = CHIP[k == 1 and 2 or k == 2 and 1 or 3]
    text(x, 13, (k == 1 and "GREEN " or k == 2 and "RED " or "BLUE ") .. v, color)
    for bit = 7, 0, -1 do -- each bit starts high: long for a 1, short for a 0
      local one = v >> bit & 1 == 1
      local high, low = one and s.t1h or s.t0h, one and s.t1l or s.t0l
      local w = math.max(1, math.min(8, math.floor(9 * high / (high + low) + 0.5)))
      screen.line(x, 38, x, 28, color)
      screen.line(x, 28, x + w, 28, color)
      screen.line(x + w, 28, x + w, 38, color)
      screen.line(x + w, 38, x + 9, 38, color)
      text(x + 1, 42, one and "1" or "0", one and C.white or C.grey)
      if one then ones = ones + 1 end
      x = x + 9
    end
    x = x + 7
  end
  rule(53)
  text(2, 56, "BIT", C.grey)
  text(50, 56, "SENT AS", C.grey)
  text(128, 56, "THE CHIP ASKS FOR", C.grey)
  for k, name in ipairs(ROWS) do
    local y, v, want = 56 + k * 10, s[name], BITS[name]
    local ok = v >= want[1] and v <= want[2]
    if cursor == FIRST_TIME - 1 + k then screen.rect(0, y - 1, 240, 9, C.dim, true) end
    text(2, y, LABELS[k], C.lgrey)
    text(50, y, string.format("%4d ns", v), ok and C.white or C.orange)
    text(128, y, want[1] .. " to " .. want[2], C.lgrey)
    text(212, y, ok and "ok" or "out", ok and C.green or C.orange)
  end
  rule(107)
  local us = ((24 - ones) * (s.t0h + s.t0l) + ones * (s.t1h + s.t1l)) / 1000
  x = pair(2, 109, "TOOK", string.format("%.1f us", us), C.cyan)
  x = pair(x, 109, "SENT", tostring(sends))
  pair(x, 109, "EACH", math.max(33, sendGap()) .. "ms")
  text(2, 117, "One way: the LED never answers.", C.grey)
end

function P.key(_, _, arrow)
  if arrow == "up" or arrow == "down" then
    cursor = FIRST_TIME + (cursor - FIRST_TIME + (arrow == "up" and -1 or 1)) % 4
  elseif arrow then
    P.enter()
    press(arrow, ROWS[cursor - FIRST_TIME + 1], arrow == "right" and 1 or -1)
  end
  return arrow
end

return P
