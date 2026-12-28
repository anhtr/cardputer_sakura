-- WAVE: the settings drawn over time. Above, when the backlight is on; below, how one
-- picture of the panel is made.

local P = { title = "WAVE", foot = "\27\26 duty|1q freq|ENT log", every = 200 }

local LEFT, WIDE, ROUNDS = 12, 72, 3 -- pixels
local EYE = 2.2                      -- how the eye sees light, as in LED Lab's CURVE

local function time(us)
  if us < 100 then return string.format("%.1f us", us) end
  if us < 1000 then return string.format("%.0f us", us) end
  return string.format("%.2f ms", us / 1000)
end

local function drawLight()
  local pwm = s.mode == "pwm"
  local freq = pwm and info and info.mode ~= "high" and info.mode ~= "low" and info.freq > 0 and info.freq or s.freq
  local on = pwm and s.duty / full() or s.mode == "high" and 1 or 0
  text(2, 13, "THE LIGHT", C.white)
  text(62, 13, pwm and freq .. " rounds a second" or "steady, no rounds", C.lgrey)
  local from, all = pwm and s.phase / full() or 0, ROUNDS * WIDE
  screen.line(LEFT, 48, LEFT + all, 48, C.yellow)
  for k = -1, ROUNDS - 1 do -- one before, whose light may reach into the first
    local a = math.max(0, math.floor((k + from) * WIDE + 0.5))
    local b = math.min(all, math.floor((k + from + on) * WIDE + 0.5))
    if b > a then screen.rect(LEFT + a, 27, b - a, 22, C.yellow, true) end
  end
  if pwm then
    for k = 0, ROUNDS do screen.line(LEFT + k * WIDE, 24, LEFT + k * WIDE, 51, C.grey) end
  end
  local us = 1000000 / freq
  local x = 2
  if pwm then
    x = pair(x, 53, "ON", time(us * on), C.yellow)
    x = pair(x, 53, "OFF", time(us * (1 - on)))
  end
  pair(x, 53, "LOOKS", string.format("%.0f %%", 100 * on ^ (1 / EYE)), C.cyan)
  if on == 1 then text(2, 63, "LED: always has power", C.green)
  elseif on == 0 then text(2, 63, "LED: no power", C.orange)
  else text(2, 63, "LED: no power for " .. time(us * (1 - on)) .. " each round", C.orange) end
end

-- ST7789 datasheet: 320 lines and the porches, each line 250 + 16 x the rate setting
-- counts of a 10 MHz clock. The panel has 320 lines, of which we see 240.
local function drawPicture()
  local line = (250 + 16 * s.rate) / 10
  local lines = 320 + 2 * s.porch
  text(2, 78, "ONE PICTURE", C.white)
  text(74, 78, string.format("%.1f ms, %.1f a second", line * lines / 1000, 1000000 / (line * lines)), C.lgrey)
  local porch = math.max(1, s.porch * 216 // lines)
  screen.rect(12, 89, 216, 12, C.grey, true)
  screen.rect(12 + porch, 89, 216 - 2 * porch, 12, C.blue, true)
  text(93, 91, "320 lines", C.black)
  text(2, 103, "PORCH", C.grey)
  text(208, 103, "PORCH", C.grey)
  text(74, 103, string.format("%.1f us a line", line), C.lgrey)
end

function P.draw(now)
  readRefresh(now)
  drawLight()
  rule(74)
  drawPicture()
  rule(112)
  local x = pair(2, 115, "MEASURED", refresh and string.format("%.1f Hz", refresh) or "-", C.green)
  pair(x, 115, "SENT IN", drawMs and string.format("%.0f ms", drawMs) or "-")
end

function P.key(k, _, arrow)
  if arrow then press(arrow, "duty", (arrow == "right" or arrow == "up") and 1 or -1, k.shift) end
  return arrow
end

return P
