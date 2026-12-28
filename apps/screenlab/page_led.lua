-- LED: at which frequency and duty of the backlight does the LED keep its color?
--
-- The backlight's pin switches the LED's power. The longer it is off in each round,
-- the sooner the LED forgets. For each cell the light goes steady on, the LED is sent
-- red once, then the light changes to the cell's frequency and duty, and the user says
-- whether the LED is still red: the app can't know, as the LED never answers.
--
-- At one frequency a lower duty means a longer time without power. So after a "no" the
-- rest of the row is taken as lost without asking; up/down go there to ask anyway.
--
-- A cell takes at least POWER_MS + SHOW_MS, so that the light and the LED never flash more
-- than 3 times a second, however fast the answers come.

local P = { title = "LED", foot = "SPC start|\24\25 cell", every = 250 }

local FREQS = { 256, 1000, 4000, 16000, 64000, 156250 }
local NAMES = { "256 Hz", "1 kHz", "4 kHz", "16 kHz", "64 kHz", "156 kHz" }
local DUTIES = { 95, 75, 50, 25, 10 } -- percent
local BITS, RED = 9, 2                -- 156250 Hz x 2^9 is as fast as it goes
local CELLS = #FREQS * #DUTIES
local POWER_MS, SHOW_MS = 180, 180
local cell, step, at, mine = 1, nil, 0, nil -- step: "power", "show" or "ask" while it runs

local function place(n) return (n - 1) // #DUTIES + 1, (n - 1) % #DUTIES + 1 end
local function duty(k) return DUTIES[k] * 512 // 100 end

-- How long the LED has no power in each round, in us.
local function gap(n)
  local row, k = place(n)
  return (512 - duty(k)) / 512 * 1000000 / FREQS[row]
end

local function stop()
  if mine then unstash(mine) end
  mine, step = nil, nil
  P.foot = "SPC start|\24\25 cell"
end

-- Shows cell `n`: first the light steady on and the LED red.
local function show(n)
  cell, step, at = n, "power", sys.millis()
  light { mode = "high" }
  s.color, s.ledOn, ledDirty = RED, true, true
end

local function start()
  if not mayFlip() then return end
  mine = stash()
  if s.led == 0 then s.led = 64 end
  P.foot = "\27\26 no / yes|SPC again"
  for n = 1, CELLS do
    if not kept[n] then show(n); return end
  end
  kept = {}
  show(1)
end

local function answer(yes)
  kept[cell] = yes and "yes" or "no"
  log(yes and "led_kept" or "led_lost")
  beep(yes and 900 or 600)
  if not yes then
    local row = place(cell)
    for n = cell + 1, row * #DUTIES do kept[n] = kept[n] or "skip" end
  end
  for n = cell + 1, CELLS do
    if not kept[n] then show(n); return end
  end
  stop()
  say("done", C.green)
end

function P.tick(now)
  if step == "power" and not ledDirty and now >= at + POWER_MS then
    local row, k = place(cell)
    light { mode = "pwm", freq = FREQS[row], bits = BITS, duty = duty(k), phase = 0 }
    step, at = "show", now
  elseif step == "show" and now >= at + SHOW_MS then
    step = "ask"
    return true
  elseif step == "power" and ledDirty then at = now end
end

local function time(us) return string.format(us < 100 and "%.1f" or "%.0f", us) end

function P.draw()
  text(2, 13, "LED kept its color?", C.white)
  text(2, 25, "DUTY %", C.lgrey)
  for k, v in ipairs(DUTIES) do text(54 + (k - 1) * 20, 25, tostring(v), C.lgrey) end
  local done, most, least = 0, nil, nil -- the longest time without power it survived, the shortest it didn't
  for n = 1, CELLS do
    local row, k = place(n)
    local x, y, v = 50 + (k - 1) * 20, 36 + (row - 1) * 12, kept[n]
    if k == 1 then text(2, y + 1, NAMES[row], C.lgrey) end
    if v == "yes" then
      screen.rect(x, y, 18, 10, C.green, true)
      text(x + 6, y + 1, "\251", C.black)
      most = math.max(most or 0, gap(n))
    elseif v == "no" then
      screen.rect(x, y, 18, 10, C.darkred, true)
      text(x + 6, y + 1, "x", C.red)
      least = math.min(least or 1e9, gap(n))
    else
      screen.rect(x, y, 18, 10, C.dim)
      if v then text(x + 6, y + 1, "x", C.dim) end
    end
    if v then done = done + 1 end
    if n == cell then screen.rect(x - 1, y - 1, 20, 12, C.yellow) end
  end
  screen.line(154, 12, 154, 108, C.dim)
  local row, k = place(cell)
  text(160, 13, NAMES[row] .. " " .. DUTIES[k] .. " %", C.cyan)
  text(160, 25, "No power for", C.lgrey)
  local us = time(gap(cell))
  screen.text(160, 35, us, C.white, 2)
  text(163 + #us * 12, 42, "us", C.white)
  text(160, 53, "each round.", C.lgrey)
  text(160, 70, "KEPT UP TO", C.lgrey)
  text(160, 79, most and time(most) .. " us" or "-", C.green)
  text(160, 91, "LOST FROM", C.lgrey)
  text(160, 100, least and time(least) .. " us" or "-", C.orange)
  rule(111)
  if step == "ask" then text(2, 114, "Is the LED still red?", C.yellow)
  elseif step then text(2, 114, "Watch the LED ...", C.lgrey)
  elseif done == CELLS then text(2, 114, "Space starts over.", C.lgrey)
  else text(2, 114, "Watch the LED. SPC starts.", C.lgrey) end
  text(172, 114, string.format("%2d of %d", done, CELLS), C.lgrey)
end

function P.key(k, c, arrow)
  if c == " " or k.space then
    if not step then start() elseif step == "ask" then show(cell) else buzz() end
  elseif arrow == "up" or arrow == "down" then
    if step and step ~= "ask" then buzz(); return true end
    cell = (cell - 1 + (arrow == "up" and -1 or 1)) % CELLS + 1
    if step then show(cell) end
  elseif arrow then
    if step == "ask" then answer(arrow == "right") else buzz() end
  else return false end
  return true
end

P.leave = stop

return P
