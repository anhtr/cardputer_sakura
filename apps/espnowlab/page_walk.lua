-- WALK: the signal of the display, one bar a second, with a beep that is higher the louder it
-- is. Five pings a second show what gets lost.

local P = { title = "WALK", foot = "SPC mark|z clear" }

local BARS, MARKS, EACH = 104, 6, 5
local BOTTOM, HIGH, FLOOR = 110, 58, -95 -- the chart: its lowest line, its height, and the dBm down there
local nextAt = 0

local function height(dbm) return math.max(1, math.min(HIGH, (dbm - FLOOR) * HIGH // 60)) end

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

local function second(r)
  local dbm = r.lost < r.count and peer().rssi or false
  walk.n = walk.n + 1
  -- dBm x 8, and in the low bits how many were lost, or false when all were
  walk[(walk.n - 1) % BARS + 1] = dbm and dbm * 8 + r.lost -- when it is full, the oldest go
  walk.sent, walk.lost = (walk.sent or 0) + r.count, (walk.lost or 0) + r.lost
  if dbm then
    walk.lo, walk.hi = math.min(walk.lo or dbm, dbm), math.max(walk.hi or dbm, dbm)
    beep(300 + 25 * math.max(0, dbm - FLOOR), 25)
  end
  redraw()
end

function P.tick(now)
  if now < nextAt or testRuns(true) or not peer() then return end
  nextAt = now + 1000
  pings(EACH, second, true)
end

function P.draw()
  local at = (walk.n - 1) % BARS + 1
  local v = walk.n > 0 and walk[at]
  if v then
    local r = v // 8
    big(2, 14, r, colorOf(r))
    text(r > -100 and 54 or 71, 14, "dBm", C.lgrey)
    text(r > -100 and 54 or 71, 28, r >= -67 and "good" or r >= -80 and "fair" or "weak", colorOf(r))
  else
    text(2, 20, peer() and "no answer" or "looking...", C.red)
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
    local w = walk[k]
    if k <= at or k > at + 3 then
      if w then box(26 + k * 2, BOTTOM - height(w // 8), 2, height(w // 8), w % 8 > 0 and C.orange or C.green)
      else box(26 + k * 2, BOTTOM - 2, 2, 2, C.red) end
    end
  end
  for k, m in ipairs(walk.marks) do
    if m.n > walk.n - BARS + 3 then -- still on the chart
      local mx = 26 + ((m.n - 1) % BARS + 1) * 2
      box(mx, 48, 1, BOTTOM - 48, C.white)
      box(mx, 48, 7, 9, C.white)
      text(mx + 1, 49, tostring(k), C.black)
    end
  end
  text(text(28, 114, "orange", C.orange), 114, ": some lost", C.grey)
  if walk.sent then
    local str = walk.lost .. " of " .. walk.sent .. " lost"
    text(236 - #str * 6, 114, str, walk.lost > 0 and C.orange or C.grey)
  end
end

function P.key(k, c)
  if c == " " or k.space then
    local v = walk.n > 0 and walk[(walk.n - 1) % BARS + 1]
    if not v then say("no signal to mark", C.orange); buzz()
    elseif #walk.marks == MARKS then say(MARKS .. " marks at most (z clears)", C.orange); buzz()
    else
      walk.marks[#walk.marks + 1] = { n = walk.n, dbm = v // 8 }
      beep(1200, 60)
    end
  elseif c == "z" then
    walk = { n = 0, marks = {} }
    nextAt = 0
    beep(500, 60)
  else return false end
  return true
end

function P.leave() stopTest(true) end

return P
