-- CURVE: why half the number doesn't look half as bright.

local P = { title = "CURVE", foot = "g curve|\27\26 dim|SPC fade", every = 66 }

local LEFT, BOTTOM, WIDE, HIGH = 26, 94, 100, 78
local FADE_MS = 4000 -- up, and as long down
local fadeAt

local function eye(v) return top() * (v / top()) ^ 2.2 end

function P.draw()
  local m = top()
  screen.rect(LEFT, BOTTOM - HIGH, WIDE + 1, HIGH + 1, C.dim)
  for k = 1, 3 do
    screen.line(LEFT + k * WIDE // 4, BOTTOM - HIGH + 1, LEFT + k * WIDE // 4, BOTTOM - 1, C.navy)
    screen.line(LEFT + 1, BOTTOM - k * HIGH // 4, LEFT + WIDE - 1, BOTTOM - k * HIGH // 4, C.navy)
  end
  for pass = 1, 2 do -- the one in use last, on top
    local bent = (pass == 2) == s.curve
    local color, last = pass == 2 and C.yellow or C.grey, BOTTOM
    for x = 4, WIDE, 4 do
      local v = x * m / WIDE
      local y = BOTTOM - math.floor((bent and eye(v) or v) * HIGH / m + 0.5)
      screen.line(LEFT + x - 4, last, LEFT + x, y, color)
      last = y
    end
  end
  local v = math.floor(math.max(s.r, s.g, s.b) * (force or 1) + 0.5)
  local out = math.floor(curved(v) + 0.5)
  local cx, cy = LEFT + v * WIDE // m, BOTTOM - out * HIGH // m
  screen.line(cx, cy, cx, BOTTOM, C.cyan)
  screen.line(LEFT, cy, cx, cy, C.cyan)
  screen.circle(cx, cy, 3, C.white, true)
  text(2, BOTTOM - HIGH, tostring(m), C.grey)
  text(14, BOTTOM - 6, "0", C.grey)
  text(0, BOTTOM - 46, "SENT", C.grey)
  text(LEFT + 34, 98, "ASKED", C.grey)
  text(LEFT + WIDE - 12, 98, tostring(m), C.grey)
  pair(138, 16, "CURVE", s.curve and "eye 2.2" or "straight", s.curve and C.orange or C.white)
  pair(138, 28, "ASKED", tostring(v))
  pair(138, 38, "SENT ", tostring(out), C.cyan)
  pair(138, 50, "LIGHT", string.format("%.0f %%", 100 * out / m))
  pair(138, 60, "LOOKS", string.format("%.0f %%", 100 * (out / m) ^ (1 / 2.2)), C.green)
  local steps, was = 0, 0
  for a = 1, m do
    local o = math.floor(curved(a) + 0.5)
    if o ~= was then steps, was = steps + 1, o end
  end
  pair(138, 74, "STEPS", steps .. " of " .. m, s.curve and not s.limit and C.orange or C.white)
  text(138, 84, s.limit and "fine enough" or "coarse: more", C.lgrey)
  text(138, 94, s.limit and "for smooth fades" or "without LIMIT", C.lgrey)
  rule(107)
  text(0, 111, "FADE", C.lgrey)
  for k = 0, 71 do -- a fade in 72 steps: how bright each one looks
    local h = math.floor(13 * (math.floor(curved(k * m // 71) + 0.5) / m) ^ (1 / 2.2) + 0.5)
    if h > 0 then screen.rect(26 + k * 3, 123 - h, 2, h, C.green, true) end
  end
end

function P.tick(now)
  if not fadeAt then return end
  local t = now - fadeAt
  if t >= 2 * FADE_MS then
    fadeAt, force = nil, nil
  else
    force = t < FADE_MS and t / FADE_MS or 2 - t / FADE_MS
  end
end

function P.leave() fadeAt, force = nil, nil end

function P.key(_, c, arrow)
  if c == " " then
    if fadeAt then P.leave() else fadeAt, force, on = sys.millis(), 0, true end
  elseif arrow then
    press(arrow, "val", (arrow == "right" or arrow == "up") and 1 or -1)
  end
  return c == " " or arrow
end

return P
