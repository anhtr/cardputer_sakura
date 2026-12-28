-- WALK: the signal, one bar a second, with a beep that is higher the louder the router is.

local P = { title = "WALK", foot = "SPC mark|z clear" }

local BARS, MARKS = 104, 6
local BOTTOM, HIGH, FLOOR = 110, 58, -95 -- the chart: its lowest line, its height, and the dBm down there
local nextAt = 0

local function height(dbm) return math.max(1, math.min(HIGH, (dbm - FLOOR) * HIGH // 60)) end
local function colorOf(dbm) return dbm >= -67 and C.green or dbm >= -80 and C.yellow or C.red end

-- A number in big figures of boxes. The strokes of each: top, two upper, middle, two lower, bottom.
local STROKES = { [0] = "1110111", "0010010", "1011101", "1011011", "0111010", "1101011", "1101111", "1010010", "1111111", "1111011" }
local BOXES = { { 0, 0, 13, 3 }, { 0, 0, 3, 12 }, { 10, 0, 3, 12 }, { 0, 10, 13, 3 }, { 0, 11, 3, 12 }, { 10, 11, 3, 12 }, { 0, 20, 13, 3 } }
local function big(x, y, n, color)
  box(x, y + 10, 8, 3, color) -- it is always below 0
  x = x + 12
  for d in tostring(math.abs(n)):gmatch("%d") do
    local on = STROKES[tonumber(d)]
    for k, b in ipairs(BOXES) do if on:byte(k) == 49 then box(x + b[1], y + b[2], b[3], b[4], color) end end
    x = x + 17
  end
end

function P.tick(now)
  if now < nextAt then return end
  nextAt = now + 1000
  local r = info.connected and info.rssi or false
  walk.n = walk.n + 1
  walk[(walk.n - 1) % BARS + 1] = r -- when it is full, the oldest go
  if r then
    walk.lo, walk.hi = math.min(walk.lo or r, r), math.max(walk.hi or r, r)
    beep(300 + 25 * math.max(0, r - FLOOR), 25)
  end
  redraw()
end

function P.draw()
  local at = (walk.n - 1) % BARS + 1
  local r = walk.n > 0 and walk[at]
  if r then
    big(2, 14, r, colorOf(r))
    text(r > -100 and 54 or 71, 14, "dBm", C.lgrey)
    text(r > -100 and 54 or 71, 28, r >= -67 and "good" or r >= -80 and "fair" or "weak", colorOf(r))
  else
    text(2, 20, info.on and "no link" or "radio off", C.red)
  end
  text(98, 14, walk.hi and "best " .. walk.hi .. "  worst " .. walk.lo or "Walk around.", C.white)
  local x = 98
  for k, m in ipairs(walk.marks) do
    text(x, k < 4 and 25 or 35, k .. ":" .. m.dbm, C.lgrey)
    x = k == 3 and 98 or x + 44
  end
  for _, dbm in ipairs { -50, -67, -80 } do
    local y = BOTTOM - height(dbm)
    text(2, y - 4, tostring(dbm), C.grey)
    box(28, y, BARS * 2, 1, C.dim)
  end
  for k = 1, math.min(walk.n, BARS) do
    local v = walk[k]
    if v and (k <= at or k > at + 3) then box(26 + k * 2, BOTTOM - height(v), 2, height(v), colorOf(v)) end
  end
  for k, m in ipairs(walk.marks) do
    if m.n > walk.n - BARS + 3 then -- still on the chart
      local mx = 26 + ((m.n - 1) % BARS + 1) * 2
      box(mx, 48, 1, BOTTOM - 48, C.white)
      box(mx, 48, 7, 9, C.white)
      text(mx + 1, 49, tostring(k), C.black)
    end
  end
  text(28, 114, "a bar a second, for " .. BARS .. " s", C.grey)
end

function P.key(k, c)
  if c == " " or k.space then
    local r = walk.n > 0 and walk[(walk.n - 1) % BARS + 1]
    if not r then say("no signal to mark", C.orange); buzz()
    elseif #walk.marks == MARKS then say(MARKS .. " marks at most (z clears)", C.orange); buzz()
    else
      walk.marks[#walk.marks + 1] = { n = walk.n, dbm = r }
      beep(1200, 60)
    end
  elseif c == "z" then
    walk = { n = 0, marks = {} }
    nextAt = 0
    beep(500, 60)
  else return false end
  return true
end

return P
