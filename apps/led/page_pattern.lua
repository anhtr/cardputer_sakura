-- PATTERN: what the LED does over time, one round drawn as it will look.

local P = { title = "PATTERN", foot = "\24\25 pick|\27\26 time|SPC off" }

local LEFT, WIDE, BOTTOM, HIGH = 70, 166, 76, 60

function P.draw()
  for k, name in ipairs(SHAPES) do
    local y = 14 + (k - 1) * 10
    if k == s.pat then screen.rect(0, y - 1, 62, 9, C.dim, true) end
    text(2, y, name, k == s.pat and C.white or C.lgrey)
  end
  local mA = 0
  for x = 0, WIDE - 1 do
    local p = x / WIDE
    local h = math.floor(shapeAt(p) * HIGH + 0.5)
    local r, g, b = askedAt(p)
    mA = mA + milliamps(toSend(r, 1), toSend(g, 2), toSend(b, 3)) / WIDE
    if h > 0 then
      screen.line(LEFT + x, BOTTOM - h, LEFT + x, BOTTOM, vivid(r, g, b))
      screen.pixel(LEFT + x, BOTTOM - h, C.white)
    end
  end
  screen.line(LEFT, BOTTOM + 1, LEFT + WIDE, BOTTOM + 1, C.grey)
  local at = LEFT + math.floor(phase * WIDE)
  screen.rect(at - 1, 13, 3, BOTTOM - 12, C.black, true)
  screen.line(at, 13, at, BOTTOM, C.white)
  text(LEFT, 80, "0", C.grey)
  text(136, 80, "one round", C.grey)
  local long = string.format("%.1f s", roundMs() / 1000)
  text(238 - #long * 6, 80, long, C.grey)
  rule(90)
  if s.pat == MORSE then
    pair(pair(2, 94, "MESSAGE", s.msg, C.yellow), 94, "DOT", s.dot .. " ms", C.cyan)
    text(2, 104, "m: type your own words, 12 letters.", C.lgrey)
  else
    local x = pair(2, 94, "ROUND", string.format("%.1f s", s.round), C.cyan)
    x = pair(x, 94, "LOWEST", s.low .. " %")
    pair(x, 94, "AVG", string.format("%.1f mA", mA))
    text(2, 104, "Over 3 a second can trigger seizures.", C.orange)
  end
  local x = pair(2, 114, "FLASHES", string.format("%.1f a second", flashes()), C.green)
  text(x, 114, "never over 3", C.lgrey)
end

function P.key(_, _, arrow)
  if arrow == "up" or arrow == "down" then change("pat", arrow == "up" and -1 or 1)
  elseif arrow then press(arrow, "round", arrow == "right" and 1 or -1) end
  return arrow
end

return P
