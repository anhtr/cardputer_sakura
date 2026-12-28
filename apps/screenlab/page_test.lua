-- TEST: the picked setting above a picture, to see what the setting does to it. Three
-- pictures, b goes on to the next: colors with a moving ball and bar; text of
-- different brightness and size, to judge a dim screen; edges and fine lines.
--
-- It draws straight to the screen, not through the 8-bit buffer of the other pages,
-- which would lose most steps of the ramps: the picture once, the top rows when
-- they change, and only what moves in each frame. The buffer is kept: freed, its memory
-- could not be had back.
--
-- Rows: header 0-9, setting 12, the picture 21-123, footer 125. In the first picture: bars
-- 21-60, grey 62-69, red, green and blue 71-94, the lane 96-123.

local P = { title = "TEST", foot = "\24\25 pick|\27\26 set|b next" }

local shown = require("rows")
package.loaded.rows = nil

local BARS = { { 255, 255, 255 }, { 255, 255, 0 }, { 0, 255, 255 }, { 0, 255, 0 }, { 255, 0, 255 }, { 255, 0, 0 },
  { 0, 0, 255 }, { 0, 0, 0 } }
local LANE_Y, LANE_H, LANE_W = 96, 28, 206 -- right of it is the checkerboard
local LANE_BG = screen.rgb(8, 8, 16)
local R, BAR_W = 8, 3
local ball, sweep = { x = 70, y = 110, vx = 110, vy = 37 }, 150 -- pixels, and pixels a second
local still, top                 -- the picture is on the screen; what the top rows show
local frames, second, volts = 0, 0, nil
local at, keys, label, name, note -- the picked row

local DRAW = {}

DRAW[1] = function()
  for k, c in ipairs(BARS) do screen.rect((k - 1) * 30, 21, 30, 40, screen.rgb(c[1], c[2], c[3]), true) end
  for k = 0, 15 do screen.rect(k * 15, 62, 15, 8, screen.rgb(k * 17, k * 17, k * 17), true) end
  for x = 0, 239 do -- a step in every column: the panel's own color steps show as bands
    local v = x * 255 // 239
    screen.line(x, 71, x, 78, screen.rgb(v, 0, 0))
    screen.line(x, 79, x, 86, screen.rgb(0, v, 0))
    screen.line(x, 87, x, 94, screen.rgb(0, 0, v))
  end
  screen.rect(0, LANE_Y, 240, LANE_H, LANE_BG, true)
  for y = LANE_Y, LANE_Y + LANE_H - 1 do -- every other pixel lit: shows flicker and crosstalk
    for x = 208 + y % 2, 239, 2 do screen.pixel(x, y, C.white) end
  end
  ball.ox = nil
end

DRAW[2] = function()
  local y = 27
  for k, c in ipairs { C.white, C.lgrey, C.grey, C.dim } do
    text(2, y, "Can you still read this?", c)
    text(166, y, k == 1 and "white" or k == 2 and "67 %" or k == 3 and "50 %" or "29 %", C.lgrey)
    y = y + 11
  end
  screen.text(2, 72, "12:45", C.white, 2)
  screen.text(68, 72, "82%", C.green, 2)
  screen.text(112, 72, "low", C.red, 2)
  screen.text(2, 92, "12:45", C.white, 4)
  screen.text(130, 92, "12:45", C.dim, 3)
end

DRAW[3] = function()
  for x = 20, 220, 20 do screen.line(x, 21, x, 123, C.dim) end
  for y = 33, 113, 20 do screen.line(0, y, 239, y, C.dim) end
  screen.rect(0, 21, 240, 103, C.white) -- all four sides should show
  screen.circle(120, 72, 48, C.cyan)
  for k = 0, 3 do screen.circle(22 + k % 2 * 195, 43 + k // 2 * 59, 18, C.green) end
  for x = 90, 118, 2 do screen.line(x, 60, x, 80, C.white) end        -- 1 on, 1 off
  for x = 124, 152, 4 do screen.rect(x, 60, 2, 21, C.white, true) end -- 2 on, 2 off
  text(101, 86, "1", C.lgrey)
  text(135, 86, "2", C.lgrey)
end

-- The header and the picked row, when something in them changed: without a buffer
-- each redraw is a blink.
local function drawTop()
  if cursor ~= at then
    at = cursor
    local n = 0
    for keys_, label_, name_, note_ in ITEMS:gmatch(ITEM) do
      n = n + 1
      if n == at then keys, label, name, note = keys_, label_, name_, note_ end
    end
  end
  local value, changed, own = shown(name)
  own = own or note
  local now = table.concat({ name, value, own, msg, tostring(s.limit), P.fps or "", volts or "" }, "|")
  if now == top then return end
  top = now
  header(volts)
  screen.rect(0, 10, 240, 11, C.black, true)
  text(2, 12, #keys == 2 and keys:sub(1, 1) .. "/" .. keys:sub(2) or keys, C.yellow)
  text(26, 12, label, C.white)
  text(84, 12, value, changed and C.orange or C.white)
  text(146, 12, own, C.lgrey)
end

local function bounce(p, v, lo, hi)
  if p < lo then return lo + (lo - p), -v end
  if p > hi then return hi - (p - hi), -v end
  return p, v
end

local function move(dt)
  local t = math.min(dt, 100) / 1000
  ball.x, ball.vx = bounce(ball.x + ball.vx * t, ball.vx, R, LANE_W - 1 - R)
  ball.y, ball.vy = bounce(ball.y + ball.vy * t, ball.vy, LANE_Y + R, LANE_Y + LANE_H - 1 - R)
  sweep = (sweep + 150 * t) % (LANE_W - BAR_W)
  local x, y, bar = math.floor(ball.x + 0.5), math.floor(ball.y + 0.5), math.floor(sweep)
  if ball.ox then -- rub both out, then draw both, so that neither leaves a hole in the other
    screen.circle(ball.ox, ball.oy, R, LANE_BG, true)
    screen.rect(ball.bar, LANE_Y, BAR_W, LANE_H, LANE_BG, true)
  end
  screen.rect(bar, LANE_Y, BAR_W, LANE_H, C.white, true)
  screen.circle(x, y, R, C.orange, true)
  ball.ox, ball.oy, ball.bar = x, y, bar
end

function P.enter() still, top, frames, second, P.fps = false, nil, 0, sys.millis(), nil end

function P.frame(now, dt)
  screen.direct(true)
  if screen.overdrawn() or repaint then still = false end -- the low-battery warning was over it, or a setting changed
  if not still then
    screen.clear(C.black)
    DRAW[picture]()
    footer()
    still, top, repaint = true, nil, false
  end
  frames = frames + 1
  if now >= second + 1000 then
    P.fps = picture == 1 and tostring((frames * 1000 + (now - second) // 2) // (now - second)) or nil
    frames, second = 0, now
    volts = batteryAvg()
  end
  volts = volts or batteryAvg()
  drawTop()
  if picture == 1 then move(dt) end
end

function P.key(k, c, arrow)
  if c == "b" then
    if mayFlip() then
      picture = picture % #DRAW + 1
      beep(700, 15)
      P.enter()
    end
    return true
  end
  return pick(arrow, k.shift)
end
function P.leave() screen.direct(false) end

return P
