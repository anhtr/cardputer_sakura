-- Screen Lab
-- version: 0.4
-- category: hardware
-- Try the backlight and the screen's panel by hand and see what each setting does
-- to the picture, the RGB LED and the battery (issue #37, ADR 0032). The LED's power
-- is switched by the backlight pin, so this is also how to find out whether some
-- backlight setting keeps the LED working below full light.
--
-- Tab switches pages: SET, READINGS, TEST, WAVE, LED, POWER, HELP. On SET, up/down pick
-- a row and left/right change it (Fn or the plain ; . , / keys); on TEST they do the same
-- to the row on top. A key changes a value by its smallest step, held down it takes big ones.
-- The letter keys are shortcuts that work on every page and move the cursor to their
-- row:
--   1 / q  backlight frequency     2 / w  its bits           3 / e  its duty
--   4 / r  dimmest duty            5 / t  phase              6 / y  fade time
--   a      PWM, steady on, off     s      fade down and up
--   7 / u  panel's SPI clock      8 / i  pictures a second  9 / o  pause between them
--   d      panel sleep             f      display            g      8 colors (idle)
--   h      inverted colors         j      16 or 18 bit       z      gamma curve
--   x      partial                 0 / p  LED brightness     - / [  LED color
--   m      LED on and off          l      limit break        k      key beeps
--   Space  fade, as s (LED and POWER: the test)
--   y / n  on LED: yes and no
--   b      on TEST: the next picture
--   Del    reset everything, with a hardware reset of the panel
--   Enter  write a log row
--   ?      help for this page      (on HELP, arrows pick the page and the item)
-- Shift makes 1 / q and 6 / y go in small steps instead of along their lists.
--
-- The screen may go dark or unreadable, so every key beeps: higher for a higher value
-- or on, lower for off, and a low buzz when nothing changed. All keys go on working
-- then, and Del or leaving the app brings the screen back. G0 works as everywhere
-- else: it turns the screen off, and the next key only turns it on again.
--
-- Flashing: more than 3 flashes a second can trigger seizures, so the backlight never
-- goes under 100 Hz, what changes the whole screen or the LED at once waits FLIP_MS
-- between two changes and doesn't repeat while its key is held, and with a dimmed
-- backlight (which cuts the LED's power, so it lights up only when it is sent a color)
-- the LED is sent at most twice a second.
--
-- Otherwise the LED is sent only when it changes, not all the time as in LED Lab:
-- that would hide whether it keeps its color. After G0, press m twice to send it again.
--
-- No setting is saved. Log rows (Enter, and every 60 s) go to log_b<boot>.csv in the
-- app's data folder: every setting, the battery, and what the backlight and the panel
-- report back.
--
-- Memory: only the page on screen is loaded (page_*.lua, and rows.lua, log.lua, help_*
-- when needed) and dropped again. What the files share is global here, and only here.
-- A page is a table: title, foot (its keys), draw(now), and if it needs them every
-- (ms between frames), key(k, c, arrow) (true: used), tick(now) each frame (true: draw
-- now), enter(), leave(), and frame(now, dt) to draw by itself, each frame, instead of
-- draw(). A page that runs a test sets busy, and puts the settings back with unstash().

C = {
  white = screen.WHITE, black = screen.BLACK, navy = screen.NAVY,
  yellow = screen.rgb(255, 255, 0), red = screen.rgb(255, 64, 64), orange = screen.rgb(255, 165, 0),
  grey = screen.rgb(128, 128, 128), lgrey = screen.rgb(170, 170, 170), green = screen.rgb(64, 224, 96),
  darkred = screen.rgb(72, 16, 16), dim = screen.rgb(73, 73, 85), cyan = screen.rgb(0, 255, 255),
  pink = screen.rgb(255, 130, 200), blue = screen.rgb(110, 170, 255),
}

-- Frequency x 2^bits can't go above this: the timer runs from the 40 MHz crystal, and
-- refuses more (seen on the device).
local LEDC_HZ = 40000000
-- Hz. Nothing below the first: it would be a visible flashing.
local FREQS = { 100, 128, 200, 256, 400, 500, 1000, 2000, 4000, 5000, 8000, 10000, 16000, 20000, 25000, 32000, 40000,
  50000, 64000, 80000, 100000, 125000, 156250, 200000, 250000, 312500, 400000, 500000, 625000, 800000, 1000000 }
local FADES = { 0, 50, 100, 200, 300, 500, 1000, 2000, 3000, 5000, 10000 } -- ms
-- The panel's SPI clock is 80 MHz / n. Its spec ends near 62 MHz, so 80 needs the
-- limit break. Each is asked a hair above 80 / n, because the divider rounds down.
local SPI = { 10000000, 13333334, 16000000, 20000000, 26666667, 40000000, 80000000 }
LEDS = { { "white", 255, 255, 255 }, { "red", 255, 0, 0 }, { "green", 0, 255, 0 }, { "blue", 0, 0, 255 } }
local LED_SAFE = 64      -- the LED's highest brightness without the limit break
local LOG_EVERY_MS = 60000
local FLIP_MS = 170      -- a flash is two changes: this keeps them at 3 a second
local LED_GAP_MS = 500   -- between two sends while the backlight cuts the LED's power

-- The firmware's defaults. freq, bits and duty are M5GFX's own backlight PWM.
D = {
  mode = "pwm", freq = 256, bits = 9, duty = 512, floor = 16, phase = 0, fadeMs = 500, spi = 6, spiHz = 40000000,
  rate = 15, porch = 12, sleep = false, disp = true, idle = false, inv = false, depth = 16, gamma = 1, partial = false,
  led = LED_SAFE, color = 1, ledOn = true, limit = false,
}
s = {}                             -- the settings
own, faded = false, false          -- the app drives the backlight (not the firmware); it is faded down
beeps = true
cursor = 1                         -- the row on SET, and the one on top of TEST
info, status, refresh, temp = nil, nil, nil, nil -- what the backlight, the panel and the chip report
drawMs = nil                       -- how long a full picture takes to send
rows, logAt = 0, 0
logName = "log_b" .. tostring(sys.boot or 0) .. ".csv"
helpAt, helpItem = 1, 1            -- HELP: what it shows
picture = 1                        -- TEST: which one
busy = false                       -- a test runs: nothing may change
kept = {}                          -- LED: what was answered, by cell
results = {}                       -- POWER: the last result of each comparison
ledDirty = false                   -- the LED is to be sent its color
msg = ""                           -- the message in the header
repaint = false                    -- a setting may have spoiled the picture that TEST draws only once

local ORDER = { "set", "read", "test", "wave", "led", "power", "help" }
local page, P = 1, nil             -- its number in ORDER, and its table
local backTo                       -- the page that ? was pressed on
local msgColor, msgUntil = C.white, 0
local held, heldAt = nil, 0        -- the key that repeats: { key name, setting, direction, small steps }
local flipAt, fadeEnd, ledAt = 0, 0, 0
local drawAt, readAt, statusAt, refreshAt = 0, 0, 0, 0
local mv, mvAt = {}, 1             -- the last 32 good battery readings
local mvHist, histAt = {}, 0       -- one average every 10 s, the last 10 minutes

-- sound and messages --------------------------------------------------------------

function beep(freq, ms) if beeps then sound.tone(freq, ms or 30) end end
function buzz() beep(160, 120) end
local function blip(n, lo, hi) beep(400 + math.floor(1200 * (n - lo) / math.max(1, hi - lo)), 25) end

-- Shows a message in the header for 4 s.
function say(str, color) msg, msgColor, msgUntil = str, color or C.white, sys.millis() + 4000 end

-- backlight -----------------------------------------------------------------------

function full() return 1 << s.bits end
function maxFreq() return LEDC_HZ >> s.bits end

-- The dimmest lit duty: FLOOR is out of 255, like M5GFX's offset.
function floorDuty() return s.floor == 0 and 1 or math.max(1, (s.floor * full() + 127) // 255) end

-- True when the backlight cuts the LED's power now and then, or all the time.
local function starved()
  return s.mode == "low" or s.mode == "pwm" and (faded or s.duty < full() or sys.millis() < fadeEnd)
end

local function applyLight()
  if s.mode ~= "pwm" then backlight.gpio(s.mode == "high")
  elseif not backlight.pwm(s.freq, s.bits, s.duty, s.phase) then return false end
  own, faded = true, false
  return true
end

-- Changes the backlight with `new` (setting = value), or puts it back if the chip refuses.
function light(new)
  local was = {}
  for k, v in pairs(new) do was[k], s[k] = s[k], v end
  if s.mode ~= "pwm" and not new.mode then return true end -- kept for when PWM is back (a)
  if applyLight() then return true end
  for k, v in pairs(was) do s[k] = v end
  say("the chip refused it", C.orange)
  buzz()
  return false
end

-- Sends the LED its color soon: see on_frame().
local function sendLed() ledDirty = true end

-- For a test: takes the settings aside, with the LED off, and gives them back.
function stash()
  local aside = { own = own }
  for k, v in pairs(s) do aside[k] = v end
  busy, s.ledOn = true, false
  sendLed()
  return aside
end

function unstash(aside)
  local mine = aside.own
  aside.own = nil
  s, busy = aside, false
  if mine then applyLight() else backlight.default() end
  own, faded = mine, false
  sendLed()
end

-- settings ------------------------------------------------------------------------

local function nextIn(list, v, d)
  for k = d > 0 and 1 or #list, d > 0 and #list or 1, d do
    if (list[k] - v) * d > 0 then return list[k] end
  end
end

-- What flips the whole screen or the LED at once.
local FLIPS = { mode = true, fade = true, sleep = true, disp = true, idle = true, inv = true, depth = true, gamma = true,
  partial = true, color = true, ledOn = true }
local MODES = { "pwm", "high", "low" }
local MODE_BEEP = { pwm = 750, high = 900, low = 600 }

local function toggle(name, fn)
  s[name] = not s[name]
  if fn then fn(s[name]) end
  beep(s[name] and 900 or 600)
end

local function setLimit()
  toggle("limit")
  if s.limit then say("over spec is allowed now", C.red); return end
  if s.spi == #SPI then s.spi, s.spiHz, repaint = #SPI - 1, lcd.spi_clock(SPI[#SPI - 1]), true end
  if s.led > LED_SAFE then s.led = LED_SAFE; sendLed() end
end

-- Down to the dimmest duty in the fade time, and back up. The hardware does it.
local function fade()
  if s.mode ~= "pwm" then say("a fade needs PWM (a)", C.orange); buzz(); return end
  if not own and not applyLight() then buzz(); return end
  if not backlight.fade(faded and s.duty or floorDuty(), s.fadeMs) then buzz(); return end
  faded, fadeEnd = not faded, sys.millis() + s.fadeMs
  beep(faded and 600 or 900)
end

-- True, and starts the wait, when enough time has passed since the last such change.
function mayFlip()
  if sys.millis() < flipAt then say("3 flashes a second at most", C.orange); buzz(); return false end
  flipAt = sys.millis() + FLIP_MS
  return true
end

-- Changes a setting down (-1) or up (1): `fast` while the key is held, `small` with Shift.
function change(name, d, fast, small)
  if busy then say("a test is running", C.orange); buzz(); return end
  drawAt, readAt, statusAt = 0, 0, 0 -- show it, and what the hardware says of it
  if FLIPS[name] then
    if not mayFlip() then return end
    repaint = true
  end
  local v = s[name]
  -- The value one step on, or nil (and a buzz) at the end.
  local function move(by, lo, hi)
    local n = math.max(lo, math.min(hi, v + d * by))
    if n == v then buzz(); return nil end
    blip(name == "rate" and hi - n or n, lo, hi)
    return n
  end
  if name == "freq" then
    local n = small and v + d * math.max(1, v // 100) or nextIn(FREQS, v, d)
    if n and n > maxFreq() then say("too fast for " .. s.bits .. " bits (w)", C.orange); n = nil end
    if not n or n < FREQS[1] then buzz()
    elseif light { freq = n } then beep(400 + 1200 * math.floor(math.log(n / 100) * 100) // 921, 25) end
  elseif name == "bits" then
    if d > 0 and v < 14 and s.freq > maxFreq() // 2 then say("needs a lower FREQ (q)", C.orange); buzz(); return end
    local n = move(1, 1, 14)
    if not n then return end
    -- The same light and phase, counted in the new steps.
    local duty = d > 0 and s.duty << 1 or (s.duty + 1) >> 1
    local phase = d > 0 and s.phase << 1 or s.phase >> 1
    light { bits = n, duty = math.min(duty, 1 << n), phase = math.min(phase, (1 << n) - 1) }
  elseif name == "duty" then
    local n = move(fast and not small and math.max(1, full() // 32) or 1, 0, full())
    if not n then return end
    if n < floorDuty() then n = d > 0 and floorDuty() or 0 end -- off below the floor
    light { duty = n }
  elseif name == "floor" then
    local n = move(fast and not small and 4 or 1, 0, 255)
    if not n then return end
    s.floor = n
    if s.duty > 0 and s.duty < floorDuty() then light { duty = floorDuty() } end
  elseif name == "phase" then
    local n = move(fast and not small and math.max(1, full() // 16) or 1, 0, full() - 1)
    if n then light { phase = n } end
  elseif name == "fadeMs" then
    local n = small and v + d * 10 or nextIn(FADES, v, d)
    if n and n >= 0 and n <= 10000 then s.fadeMs = n; blip(n, 0, 10000) else buzz() end
  elseif name == "mode" then
    local n = 1
    for k, m in ipairs(MODES) do if m == v then n = (k - 1 + d) % 3 + 1 end end
    if light { mode = MODES[n] } then beep(MODE_BEEP[s.mode]) end
  elseif name == "fade" then fade()
  elseif name == "spi" then
    if v == #SPI - 1 and d > 0 and not s.limit then say("80 MHz without LIMIT (l)", C.orange); buzz(); return end
    local n = move(1, 1, #SPI)
    if n then s.spi, s.spiHz, repaint = n, lcd.spi_clock(SPI[n]), true end
  elseif name == "rate" then -- up is faster, which is a lower number for the panel
    d = -d
    local n = move(1, 0, 31)
    if n then s.rate = n; lcd.frame_rate(n) end
  elseif name == "porch" then
    local n = move(fast and not small and 4 or 1, 1, 127)
    if n then s.porch = n; lcd.porch(n, n) end
  elseif name == "sleep" then toggle(name, lcd.sleep)
  elseif name == "disp" then toggle(name, lcd.display)
  elseif name == "idle" then toggle(name, lcd.idle)
  elseif name == "inv" then toggle(name, lcd.invert)
  elseif name == "partial" then toggle(name, lcd.partial)
  elseif name == "depth" then
    s.depth = v == 16 and 18 or 16
    lcd.color_depth(s.depth)
    beep(s.depth == 18 and 900 or 600)
  elseif name == "gamma" then
    s.gamma = (v - 1 + d) % 4 + 1
    lcd.gamma(s.gamma)
    blip(s.gamma, 1, 4)
  elseif name == "led" then
    local n = move(fast and not small and 8 or 1, 0, s.limit and 255 or LED_SAFE)
    if n then s.led = n; sendLed() elseif d > 0 and not s.limit then say("more without LIMIT (l)", C.orange) end
  elseif name == "color" then
    s.color = (v - 1 + d) % #LEDS + 1
    sendLed()
    blip(s.color, 1, #LEDS)
  elseif name == "ledOn" then toggle(name, sendLed)
  elseif name == "limit" then setLimit()
  elseif name == "beeps" then
    beeps = not beeps
    beep(900)
  end
end

local function defaults() for k, v in pairs(D) do s[k] = v end end

local function resetAll()
  if not mayFlip() then return end
  if P.leave then P.leave() end
  backlight.default()
  lcd.reset() -- the screen goes dark and comes back, a flash of its own of about 0.2 s
  flipAt = sys.millis() + FLIP_MS
  defaults()
  own, faded, beeps = false, false, true
  kept, results, picture = {}, {}, 1
  sendLed()
  beep(1200, 200)
  say("reset")
  if P.enter then P.enter() end -- the panel lost its picture
end

-- readings ------------------------------------------------------------------------

function batteryAvg()
  if #mv == 0 then return nil end
  local sum = 0
  for _, v in ipairs(mv) do sum = sum + v end
  return sum / #mv
end

function drain() -- mV a minute over the last 10 minutes, nil for the first one
  if #mvHist < 7 then return nil end
  return (mvHist[#mvHist] - mvHist[1]) / ((#mvHist - 1) * 10 / 60)
end

local function read(now)
  local v = sys.battery_mv and sys.battery_mv() or 0
  if v > 0 and v < 5000 then mv[mvAt] = v; mvAt = mvAt % 32 + 1 end
  if now >= histAt and #mv > 0 then
    histAt = now + 10000
    mvHist[#mvHist + 1] = batteryAvg()
    if #mvHist > 61 then table.remove(mvHist, 1) end
  end
  if now >= readAt then
    readAt = now + 500
    info = backlight.info()
    temp = sys.temp and sys.temp() or nil
  end
  if now >= statusAt then
    statusAt = now + 1000
    status = lcd.status()
  end
end

-- Takes 0.1 s, so only now and then.
function readRefresh(now)
  if now < refreshAt then return end
  refreshAt = now + 3000
  refresh = lcd.refresh_hz()
end

function bit(v, n) return (v >> n) & 1 == 1 end

-- What the panel says against what was set: true when all of it fits, nil when it
-- doesn't answer.
function panelFits()
  if not status or status == 0 or status == -1 then return nil end
  return bit(status, 17) == not s.sleep and bit(status, 10) == s.disp and bit(status, 19) == s.idle
    and bit(status, 18) == s.partial and bit(status, 13) == not s.inv -- the board inverts by default
    and (status >> 20) & 7 == (s.depth == 18 and 6 or 5) and (status >> 6) & 7 == s.gamma - 1
end

-- files ---------------------------------------------------------------------------

-- Runs a file of the app and drops it again.
function run(name, ...)
  local f = require(name)
  package.loaded[name] = nil
  return f(...)
end

-- True once the row is on the card.
function log(why, ...)
  logAt = sys.millis() + LOG_EVERY_MS
  local ok = run("log", why, ...)
  if ok then rows = rows + 1 else say("log: SD card error", C.red) end
  return ok
end

-- drawing (Font0 is 6 x 8; 40 characters a line) -------------------------------------

function text(x, y, str, color)
  screen.text(x, y, str, color, 1)
  return x + #str * 6
end

function tag(x, y, str, bg)
  screen.rect(x, y - 1, #str * 6 + 1, 9, bg, true)
  text(x + 1, y, str, C.black)
  return x + #str * 6 + 1
end

function pair(x, y, label, value, color)
  x = text(x, y, label, C.lgrey)
  return text(x + 6, y, value, color or C.white) + 8
end

function rule(y) screen.rect(0, y, 240, 1, C.dim, true) end
function onOff(v) return v and "on" or "off" end

function fmtMhz(hz)
  return hz % 1000000 == 0 and string.format("%d MHz", hz // 1000000) or string.format("%.1f MHz", hz / 1000000)
end

function header(volts)
  screen.rect(0, 0, 240, 10, C.navy, true)
  local x = text(text(2, 1, "SCREEN", C.white) + 6, 1, P.title, C.yellow)
  if msg ~= "" then
    local str = msg:sub(1, 30)
    screen.rect(232 - #str * 6, 0, 8 + #str * 6, 10, C.navy, true) -- a long one goes over the title
    text(238 - #str * 6, 1, str, msgColor)
    return
  end
  if P.fps then text(x + 6, 1, P.fps .. " fps", C.lgrey) end
  volts = volts or batteryAvg()
  local right, limit = volts and string.format("%.0f mV", volts) or "", s.limit and " LIMIT" or ""
  text(text(238 - 6 * (#right + #limit), 1, right, C.green), 1, limit, C.red)
end

-- What the keys do on this page: key and word, a "!" before a red key.
function footer()
  screen.rect(0, 125, 240, 10, C.darkred, true)
  local x = 2
  for red, key, word in ("!DEL reset|" .. P.foot .. "|TAB page"):gmatch("(!?)([^| !]+) ([^|]+)") do
    x = tag(x, 126, key, red == "" and C.yellow or C.red)
    x = text(x + 3, 126, word, C.white) + 4
  end
end

local function drawScreen(now)
  screen.clear(C.black)
  P.draw(now)
  if P.title then -- HELP fills the screen
    header()
    footer()
  end
  local t0 = sys.millis()
  screen.show()
  local dt = sys.millis() - t0
  drawMs = drawMs and drawMs * 0.9 + dt * 0.1 or dt
end

-- The rows of the SET page, one a line (text takes less memory than tables):
-- shortcut keys|label|setting|note (rows.lua has the notes that change)
ITEMS = [[
1q|FREQUENCY|freq|
2w|BITS|bits|steps for DUTY
3e|DUTY|duty|
4r|FLOOR|floor|
5t|PHASE|phase|when it goes on
6y|FADE TIME|fadeMs|for s and Space
a|BACKLIGHT|mode|PWM, or steady
s|FADE|fade|down and up
7u|SPI CLOCK|spi|
8i|REFRESH|rate|
9o|PORCH|porch|pause per frame
d|SLEEP|sleep|panel stops
f|DISPLAY|disp|off: blank
g|IDLE|idle|only 8 colors
h|INVERT|inv|like a negative
j|COLORS|depth|for each dot
z|GAMMA|gamma|4 curves
x|PARTIAL|partial|middle only
0p|LED|led|
-[|LED COLOR|color|white, R, G, B
m|LED ON|ledOn|twice: resend
l|LIMIT|limit|
k|SOUND|beeps|key beeps
]]
ITEM = "([^|\n]+)|([^|]+)|([^|]+)|([^\n]*)\n"
N_ITEMS = 23

function itemName(n)
  for _, _, name in ITEMS:gmatch(ITEM) do
    n = n - 1
    if n == 0 then return name end
  end
end

-- keys ----------------------------------------------------------------------------

-- Arrow keys arrive as k.up.. with Fn, or as the plain ; . , / characters.
local ARROWS = { [";"] = "up", ["."] = "down", [","] = "left", ["/"] = "right" }
-- With Shift a key gives another character. The shortcuts go by the key.
local SHIFTED = { ["!"] = "1", ["@"] = "2", ["#"] = "3", ["$"] = "4", ["%"] = "5", ["^"] = "6", ["&"] = "7", ["*"] = "8",
  ["("] = "9", [")"] = "0", ["_"] = "-", ["{"] = "[" }

-- Changes `name` now, and on while the key is held.
function press(key, name, d, small)
  change(name, d, false, small)
  if not FLIPS[name] and name ~= "limit" and name ~= "beeps" then
    held, heldAt = { key, name, d, small }, sys.millis() + 400
  end
end

-- What the arrows do on SET and TEST.
function pick(arrow, small)
  if arrow == "up" or arrow == "down" then
    cursor = (cursor - 1 + (arrow == "up" and -1 or 1)) % N_ITEMS + 1
    beep(700 + 20 * cursor, 15)
  elseif arrow then
    press(arrow, itemName(cursor), arrow == "right" and 1 or -1, small)
  end
  return arrow
end

local function openPage(n)
  if P and P.leave then P.leave() end
  local name = "page_" .. ORDER[n]
  page, P, held = n, nil, nil
  collectgarbage() -- the old page goes before the new one comes
  P = require(name)
  package.loaded[name] = nil -- kept only by P
  if P.enter then P.enter() end
  drawAt = 0
end

-- lifecycle -----------------------------------------------------------------------

function on_start()
  screen.buffered(true)
  if not backlight or not lcd or not screen.direct then
    screen.clear(C.black)
    text(4, 60, "Screen Lab needs firmware 0.17 or newer", C.white)
    screen.show()
    return
  end
  collectgarbage("setpause", 120) -- clean up early: the firmware needs memory too
  led.brightness(LED_SAFE) -- the first LED call puts the backlight at full (ADR 0023)
  info = backlight.info()
  if info.mode == "default" and info.bits == D.bits then D.duty = info.duty end
  defaults()
  sendLed()
  openPage(1)
  logAt = sys.millis() + LOG_EVERY_MS
end

function on_key(k)
  if not P then return end
  drawAt, held = 0, nil -- show the change at once
  local c = k.char and k.char:lower()
  local arrow = k.up and "up" or k.down and "down" or k.left and "left" or k.right and "right" or (c and ARROWS[c])
  if P.key and P.key(k, c, arrow) then return end
  if k.backspace or k.delete then resetAll(); return end
  if k.tab then
    helpAt, helpItem = 1, 1 -- HELP opens on its cheat sheet
    openPage(backTo or page % #ORDER + 1)
    backTo = nil
    beep(700, 15)
    return
  end
  if c == "?" and P.title then
    backTo, helpAt, helpItem = page, page + 2, 1 -- the help pages are the cheat sheet, START HERE and then these
    openPage(#ORDER)
    return
  end
  if k.space or c == " " then
    change("fade", 1)
  elseif k.enter then
    if log("mark") then
      say("log row " .. rows .. " written")
      beep(880, 200)
    else
      buzz()
    end
  elseif P.title and c then -- not on HELP, which shows no settings
    c = SHIFTED[c] or c
    local n = 0
    for keys, _, name in ITEMS:gmatch(ITEM) do
      n = n + 1
      local at = keys:find(c, 1, true)
      if at then
        cursor = n
        press(c, name, at == 1 and 1 or -1, k.shift)
        return
      end
    end
  end
end

function on_frame(dt)
  if not P then return end
  local now = sys.millis()
  read(now)
  if held and now >= heldAt then
    if keys.down(held[1]) then
      change(held[2], held[3], true, held[4])
      heldAt = now + 70
    else held = nil end
  end
  if ledDirty and now >= ledAt then
    local c = LEDS[s.color]
    led.brightness(s.led)
    if s.ledOn then led.set(c[2], c[3], c[4]) else led.set(0, 0, 0) end
    ledDirty, ledAt = false, now + (starved() and LED_GAP_MS or 0)
  end
  if P.tick and P.tick(now) then drawAt = 0 end
  if now >= logAt and not busy then log("auto") end
  if msg ~= "" and now >= msgUntil then msg = "" end
  if P.frame then P.frame(now, dt)
  elseif now >= drawAt then
    drawScreen(now)
    drawAt = now + (P.every or 100)
  end
end

function on_exit()
  if P and P.leave then P.leave() end
end
