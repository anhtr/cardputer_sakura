-- COLOR: pick one by eye, and see what each chip in the LED does for it.

local P = { title = "COLOR", foot = "\24\25 pick|\27\26 set|ENT log" }

local NAMES = { "red", "orange", "yellow", "lime", "green", "sea green", "cyan", "sky blue", "blue", "violet", "magenta", "pink" }
local PICK = { "hue", "sat", "val", "r", "g", "b" }
local WAVE = { "623nm", "516nm", "470nm" } -- typical (the LED's datasheet)
local LEFT, WIDE = 104, 104 -- the three bars

-- The picked color for the box. A white is shown as the screen makes it, whose own
-- equal values are a neutral white and whose curve is the eye's.
local function box()
  if s.kelvin == 0 then return vivid(s.r, s.g, s.b) end
  local c = { s.r, s.g, s.b }
  for k = 1, 3 do c[k] = (curved(c[k]) * (s.bal and 1 or 1 / BALANCE[k])) ^ (1 / 2.2) end
  return vivid(c[1], c[2], c[3])
end

function P.draw()
  screen.rect(2, 13, 62, 40, C.grey)
  screen.rect(4, 15, 58, 36, box(), true)
  local name = hsv[3] == 0 and "off" or (hsv[2] < 12 or s.kelvin > 0) and "white" or NAMES[(hsv[1] + 15) // 30 % 12 + 1]
  text(33 - #name * 3, 56, name, C.white)
  for k, label in ipairs { "HUE", "SAT", "BRIGHT" } do
    local y, here = 13 + (k - 1) * 15, picked == k
    if here then screen.rect(66, y - 1, 174, 13, C.dim, true) end
    text(68, y + 2, label, here and C.white or C.lgrey)
    for x = 0, WIDE - 1, 4 do
      local f, c = x / (WIDE - 1), C.navy -- navy: past the limit
      if k == 1 then c = screen.rgb(hsvToRgb(f * 359, 100, 255))
      elseif k == 2 then c = screen.rgb(hsvToRgb(hsv[1], f * 100, 255))
      elseif f <= top() / 255 then c = screen.rgb(hsvToRgb(hsv[1], hsv[2], 40 + 215 * f)) end
      screen.rect(LEFT + x, y + 1, 4, 9, c, true)
    end
    local at = LEFT + hsv[k] * (WIDE - 1) // (k == 1 and 359 or k == 2 and 100 or 255)
    screen.rect(at - 1, y - 1, 4, 13, C.black, true)
    screen.rect(at, y, 2, 11, C.white, true)
    text(212, y + 2, hsv[k] .. (k == 1 and "\248" or k == 2 and "%" or ""), C.white)
  end
  rule(67)
  text(2, 70, "CHIP", C.grey)
  text(50, 70, "ASKED", C.grey)
  text(86, 70, "SENT", C.grey)
  text(122, 70, "LIGHT", C.grey)
  text(204, 70, "WAVE", C.grey)
  local all = 0
  for k = 1, 3 do
    local y, want = 80 + (k - 1) * 10, s[PICK[k + 3]]
    local out = toSend(want, k)
    if picked == k + 3 then screen.rect(0, y - 1, 240, 9, C.dim, true) end
    text(2, y, k == 1 and "RED" or k == 2 and "GREEN" or "BLUE", CHIP[k])
    text(50, y, string.format("%3d", want), C.white)
    text(86, y, string.format("%3d", out), out ~= want and C.orange or C.white)
    local mcd = MCD[k] * out / 255
    all = all + mcd
    screen.rect(122, y, math.max(1, math.floor(mcd * 40 / (MCD[2] * top() / 255))), 7, CHIP[k], true)
    text(166, y, string.format("%3.0f", mcd), C.white)
    text(204, y, WAVE[k], C.lgrey)
  end
  rule(111)
  local x = pair(2, 114, "LIGHT", string.format("%.0f mcd", all), C.cyan)
  x = pair(x, 114, "WHITE", s.kelvin == 0 and "off" or s.kelvin .. "K", s.kelvin ~= 0 and C.orange or C.white)
  if x < 176 then pair(x, 114, "BALANCE", onOff(s.bal), s.bal and C.orange or C.white) end
end

function P.key(_, _, arrow)
  if arrow == "up" or arrow == "down" then
    picked = (picked - 1 + (arrow == "up" and -1 or 1)) % #PICK + 1
  elseif arrow then
    press(arrow, PICK[picked], arrow == "right" and 1 or -1)
  end
  return arrow
end

return P
