-- LED: at which frequency and duty of the backlight does the LED keep its color?
--
-- The backlight's pin switches the LED's power. The longer it is off in each round,
-- the sooner the LED forgets. For each cell the light runs at the cell's
-- frequency but on all the time, the LED is sent red once, then only the duty goes down,
-- and the user says whether the LED is still red: the app can't know, as the LED never
-- answers. Only the duty, because a new frequency makes the firmware let go of the pin
-- for a moment, which may cut the LED's power by itself.
--
-- At one frequency a lower duty means a longer time without power. So after a "no" the
-- rest of the row is taken as lost without asking; the arrows go there to ask anyway.
--
-- A cell takes at least SETTLE_MS + POWER_MS + SHOW_MS, so that the light and the LED never flash more
-- than 3 times a second, however fast the answers come.

local IDLE, ASKING = "SPC start|\24\25\27\26 cell", "Y yes|N no|SPC again"
local P = { title = "LED", foot = IDLE, every = 250 }

local FREQS = { 256, 1000, 4000, 16000, 64000, 156250 }
local NAMES = { "256 Hz", "1 kHz", "4 kHz", "16 kHz", "64 kHz", "156 kHz" }
local DUTIES = { 95, 75, 50, 25, 10 } -- percent
local BITS, RED = 8, 2                -- 156250 Hz x 2^8 is as fast as it goes
local FULL = 1 << BITS
local CELLS = #FREQS * #DUTIES
local SETTLE_MS, POWER_MS, SHOW_MS = 60, 160, 180
local moved = false -- the arrows picked the cell while no test ran: start there
local cell, step, at, mine = 1, nil, 0, nil -- step: "settle", "power", "show" or "ask" while it runs

local function place(n) return (n - 1) // #DUTIES + 1, (n - 1) % #DUTIES + 1 end
local function duty(k) return DUTIES[k] * FULL // 100 end

-- How long the LED has no power in each round, in us.
local function gap(n)
  local row, k = place(n)
  return (FULL - duty(k)) / FULL * 1000000 / FREQS[row]
end

local function stop()
  if mine then unstash(mine) end
  mine, step, moved = nil, nil, false
  P.foot = IDLE
end

-- Shows cell `n`: first its frequency, with the light on all the time. False if the chip
-- can't do it: then nobody is asked about a light that never changed.
local function show(n)
  cell, step, at = n, "settle", sys.millis()
  if light { mode = "pwm", freq = FREQS[place(n)], bits = BITS, duty = FULL, phase = 0 } then
    if kept[n] == "none" then kept[n] = nil end
    return true
  end
  kept[n], step = "none", "ask"
  return false
end

-- Goes on to the first cell from `n` without an answer. False if there is none.
local function nextCell(n)
  for k = n, CELLS do
    if not kept[k] and show(k) then return true end
  end
  return false
end

local function start()
  if not mayFlip() then return end
  mine = stash()
  if s.led == 0 then s.led = 64 end
  P.foot = ASKING
  if moved then moved = false; show(cell); return end
  if nextCell(1) then return end
  kept = {}
  if not nextCell(1) then stop() end
end

local function answer(yes)
  if kept[cell] == "none" then buzz(); return end
  kept[cell] = yes and "yes" or "no"
  log(yes and "led_kept" or "led_lost")
  beep(yes and 900 or 600)
  if not yes then
    local row = place(cell)
    for n = cell + 1, row * #DUTIES do kept[n] = kept[n] or "skip" end
  end
  if not nextCell(cell + 1) then
    stop()
    say("done", C.green)
  end
end

function P.tick(now)
  if step == "settle" and now >= at + SETTLE_MS then
    s.color, s.ledOn, ledDirty = RED, true, true
    step, at = "power", now
  elseif step == "power" and not ledDirty and now >= at + POWER_MS then
    local _, k = place(cell)
    light { duty = duty(k) } -- the same frequency and bits: the pin stays as it is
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
      if v then text(x + 6, y + 1, v == "none" and "-" or "x", C.dim) end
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
  if step == "ask" and kept[cell] == "none" then text(2, 114, "The chip can't do this.", C.orange)
  elseif step == "ask" then
    local x = text(2, 114, "Still red?", C.white) + 8
    x = text(tag(x, 114, "Y", C.green) + 3, 114, "yes", C.green) + 10
    text(tag(x, 114, "N", C.red) + 3, 114, "no", C.red)
  elseif step then text(2, 114, "Watch the LED ...", C.lgrey)
  elseif moved then text(2, 114, "Space asks this cell.", C.lgrey)
  elseif most and least and most >= least then text(2, 114, "Mixed: see ? about it.", C.orange)
  elseif done == CELLS then text(2, 114, "Space starts over.", C.lgrey)
  else text(2, 114, "Watch the LED. SPC starts.", C.lgrey) end
  text(172, 114, string.format("%2d of %d", done, CELLS), C.lgrey)
end

function P.key(k, c, arrow)
  if c == " " or k.space then
    if not step then start() elseif step == "ask" then show(cell) else buzz() end
  elseif arrow then
    if step and step ~= "ask" then buzz(); return true end
    local by = (arrow == "up" or arrow == "down") and #DUTIES or 1
    if arrow == "up" or arrow == "left" then by = -by end
    cell = (cell - 1 + by) % CELLS + 1
    if step then show(cell) else moved = true end
  elseif c == "y" or c == "n" then -- on this page y is never FADE TIME
    if step == "ask" then answer(c == "y") else buzz() end
  else return false end
  return true
end

P.leave = stop

return P
