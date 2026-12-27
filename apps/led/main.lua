-- LED Lab
-- version: 0.3
-- category: hardware
-- Try the RGB LED by hand: its color, patterns, dimming curve and current, and the
-- bits that are sent to it (ADR 0043).
--
-- Tab switches pages: SET, COLOR, PATTERN, CURVE, POWER, RAW, HELP. On SET,
-- up/down pick a row and left/right change it (Fn or the plain ; . , / keys). A key
-- changes a number by one, held down it goes faster. The letter keys are shortcuts
-- that work on every page and move the cursor to their row:
--   1 / q  red      2 / w  green    3 / e  blue      0 to 64, or 255 without LIMIT
--   4 / r  hue      5 / t  saturation   6 / y  brightness
--   7 / u  white from warm to cool      b      balance: evens out the three chips
--   g      dimming curve                a      pattern
--   8 / i  how long a round takes       9 / o  how far a pattern dims
--   m      type a Morse message         0 / p  screen backlight
--   d      how often the color is sent
--   z / x, c / v, f / h, n / j  the four times a bit is made of (firmware 0.25)
--   l      limit break                  k      key beeps
--   Space  LED off and on (CURVE: a slow fade; POWER: the battery test)
--   Del    reset everything             Enter  write a log row
--   ?      help for this page           (on HELP, arrows pick the page and the item)
--
-- The LED (WS2812B-2020) has a red, a green and a blue chip, each dimmed by a value
-- of 0 to 255. Current and light are worked out from its datasheet, not measured.
--
-- Flashing: no pattern goes over MAX_FLASHES a second, whatever is set, because
-- faster ones can trigger seizures. The backlight pin also powers the LED: below 255
-- the LED loses its color many times a second and lights up only when it is sent
-- again, so then it is sent at most twice a second.
--
-- The color and pattern are kept in state.txt. The limit break, the backlight and
-- the bit times start as usual each time. Log rows (Enter, the battery test, and
-- every 60 s) go to log_b<boot>.csv in the app's data folder.
--
-- Memory: only the page on screen is loaded (page_*.lua, and store.lua, log.lua, help_*
-- when needed) and dropped again. What the files share is global here, and only here.
-- A page is a table: title, foot (its keys), draw(now), and if it needs them every
-- (ms between frames), key(k, c, arrow) (true: used), tick(now) each frame,
-- enter() and leave().

C = {
  white = screen.WHITE, black = screen.BLACK, navy = screen.NAVY,
  yellow = screen.rgb(255, 255, 0), red = screen.rgb(255, 64, 64), orange = screen.rgb(255, 165, 0),
  grey = screen.rgb(128, 128, 128), lgrey = screen.rgb(170, 170, 170), green = screen.rgb(64, 224, 96),
  darkred = screen.rgb(72, 16, 16), dim = screen.rgb(73, 73, 85), cyan = screen.rgb(0, 255, 255),
  pink = screen.rgb(255, 130, 200), blue = screen.rgb(110, 170, 255),
}
CHIP = { C.red, C.green, C.blue }

-- From the WS2812B-2020 datasheet (V1.3), for a chip at 255.
MA = 12                            -- current, mA
MCD = { 200, 600, 160 }            -- light, typical
BITS = { t0h = { 220, 380 }, t0l = { 580, 1000 }, t1h = { 580, 1000 }, t1l = { 580, 1000 } } -- ns

-- What makes equal values a neutral white (6500 K), worked out from MCD and the
-- chips' colors.
BALANCE = { 1, 0.68, 0.345 }
local SAFE = 64                    -- a chip's highest value without the limit break
local GAMMA = 2.2                  -- the eye curve
local MAX_FLASHES = 3              -- a second (W3C, WCAG 2.3.1)
local DIM_GAP = 500                -- ms between sends while the backlight starves the LED
local LOG_EVERY_MS = 60000

SHAPES = { "steady", "blink", "breathe", "heartbeat", "candle", "rainbow", "morse" }
MORSE = 7
local FLASHES = { 0, 1, 1, 3, 5, 4, 0 } -- in one round, counted so that no second has more than MAX_FLASHES
local RESENDS = { 1, 2, 10, 30 }

D = { r = 64, g = 30, b = 5, kelvin = 0, bal = false, curve = false, pat = 1, round = 3.0, low = 0, msg = "SOS",
  dot = 200, scr = 255, resend = 30, limit = false, t0h = 300, t0l = 900, t1h = 900, t1l = 300 }
s, hsv = {}, { 25, 92, 64 }        -- settings; hue, saturation and brightness as set
on, beeps = true, true
cursor, picked = 1, 1              -- the row on SET, and on COLOR
phase = 0                          -- where in the round the pattern is, 0..1
force = nil                        -- a page drives the LED: 0..1 of the color, without the pattern
busy = false                       -- the battery test runs: nothing may change
result = nil                       -- its last result
sends = 0
helpAt, helpItem = 1, 1            -- HELP: what it shows

local ORDER = { "set", "color", "pattern", "curve", "power", "raw", "help" }
local page, P = 1, nil             -- its number in ORDER, and its table
local backTo                       -- the page that ? was pressed on
local typing                       -- the Morse message while it is typed
local bits = ""                    -- the message as a 1 or 0 for each dot's time
local msg, msgColor, msgUntil = "", C.white, 0
local sendAt, drawAt, logAt, saveAt = 0, 0, 0, nil
local held, heldAt = nil, 0        -- the key that repeats: { key name, what it does }
local rows = 0
local mv, mvAt = {}, 1             -- the last 32 good battery readings
local mvHist, histAt = {}, 0       -- one average every 10 s, the last 10 minutes

-- sound and messages --------------------------------------------------------------

function beep(freq, ms) if beeps then sound.tone(freq, ms or 30) end end
function buzz() beep(160, 120) end

-- Shows a message in the header for 4 s.
function say(str, color) msg, msgColor, msgUntil = str, color or C.white, sys.millis() + 4000 end

-- color ---------------------------------------------------------------------------

function top() return s.limit and 255 or SAFE end

-- h 0..360, sat 0..100, v 0..255 -> r, g, b 0..255
function hsvToRgb(h, sat, v)
  local c = v * sat / 100
  local x, m = c * (1 - math.abs((h / 60) % 2 - 1)), v - c
  local r, g, b
  if h < 60 then r, g, b = c, x, 0 elseif h < 120 then r, g, b = x, c, 0
  elseif h < 180 then r, g, b = 0, c, x elseif h < 240 then r, g, b = 0, x, c
  elseif h < 300 then r, g, b = x, 0, c else r, g, b = c, 0, x end
  local function byte(n) return math.max(0, math.min(255, math.floor(n + m + 0.5))) end
  return byte(r), byte(g), byte(b)
end

function rgbToHsv(r, g, b)
  local mx, mn = math.max(r, g, b), math.min(r, g, b)
  local d, h = mx - mn, 0
  if d > 0 then
    if mx == r then h = 60 * (((g - b) / d) % 6)
    elseif mx == g then h = 60 * ((b - r) / d + 2)
    else h = 60 * ((r - g) / d + 4) end
  end
  return math.floor(h + 0.5) % 360, mx > 0 and math.floor(d / mx * 100 + 0.5) or 0, mx
end

-- What is sent to a chip when `v` is asked: through the curve, then the balance.
function curved(v) return s.curve and top() * (v / top()) ^ GAMMA or v end
function toSend(v, chip)
  return math.floor(curved(v) * (s.bal and BALANCE[chip] or 1) + 0.5)
end

-- The three values for a white of s.kelvin, so that the curve and the balance make
-- it come out right: the color of that temperature (Kang et al. 2002), split over the
-- chips' own colors.
local function applyWhite()
  local t = s.kelvin / 1000
  local x, y
  if t <= 4 then x = -0.2661239 / t ^ 3 - 0.2343589 / t ^ 2 + 0.8776956 / t + 0.17991
  else x = -3.0258469 / t ^ 3 + 2.1070379 / t ^ 2 + 0.2226347 / t + 0.24039 end
  if t <= 2.222 then y = -1.1063814 * x ^ 3 - 1.3481102 * x ^ 2 + 2.18555832 * x - 0.20219683
  elseif t <= 4 then y = -0.9549476 * x ^ 3 - 1.37418593 * x ^ 2 + 2.09137015 * x - 0.16748867
  else y = 3.081758 * x ^ 3 - 5.8733867 * x ^ 2 + 3.75112997 * x - 0.37001483 end
  local X, Z = x / y, (1 - x - y) / y
  local part = { 0.470909 * X - 0.078133 - 0.068387 * Z, -0.477877 * X + 1.094087 - 0.013699 * Z,
    0.006969 * X - 0.015954 + 0.082086 * Z }
  local most = 0
  for k = 1, 3 do
    part[k] = math.max(0, part[k]) / MCD[k] / (s.bal and BALANCE[k] or 1)
    most = math.max(most, part[k])
  end
  for k = 1, 3 do part[k] = math.floor(hsv[3] * (part[k] / most) ^ (s.curve and 1 / GAMMA or 1) + 0.5) end
  s.r, s.g, s.b = part[1], part[2], part[3]
  hsv[1], hsv[2] = rgbToHsv(s.r, s.g, s.b)
end

-- The hue at full strength for the screen, where 30,14,2 would look black.
function vivid(r, g, b)
  local most = math.max(r, g, b)
  if most < 0.5 then return C.black end
  return screen.rgb(math.floor(r * 255 / most), math.floor(g * 255 / most), math.floor(b * 255 / most))
end

function milliamps(r, g, b) return (r + g + b) * MA / 255 end

-- patterns ------------------------------------------------------------------------

local CODE = "A.-B-...C-.-.D-..E.F..-.G--.H....I..J.---K-.-L.-..M--N-.O---P.--.Q--.-R.-.S...T-U..-V...-W.--X-..-Y-.--Z--.."
  .. "0-----1.----2..---3...--4....-5.....6-....7--...8---..9----."

local function encode()
  bits = ""
  for c in s.msg:gmatch(".") do
    if c == " " then bits = bits .. "0000" end -- with the letter's own end, a word's pause of 7
    for e in (CODE:match(c .. "([.-]+)") or ""):gmatch(".") do bits = bits .. (e == "." and "10" or "1110") end
    if c ~= " " then bits = bits .. "00" end
  end
  bits = bits .. "0000"
end

-- A round's length in ms, and the most flashes a second it can give.
function roundMs() return s.pat == MORSE and #bits * s.dot or math.floor(s.round * 1000) end
function flashes() return s.pat == MORSE and 500 / s.dot or FLASHES[s.pat] / s.round end
local function shortest() return math.max(0.4, math.ceil(FLASHES[s.pat] * 10 / MAX_FLASHES) / 10) end

-- The pattern at `p` (0..1 of a round): how bright, 0..1, and a hue if it has its own.
function shapeAt(p)
  local name, l = SHAPES[s.pat], 1
  if name == "blink" then l = p < 0.5 and 1 or 0
  elseif name == "breathe" then l = (1 - math.cos(p * 2 * math.pi)) / 2
  elseif name == "heartbeat" then
    l = math.min(1, math.exp(-((p - 0.15) / 0.05) ^ 2) + 0.7 * math.exp(-((p - 0.36) / 0.05) ^ 2))
  elseif name == "candle" then
    l = 0.72 + 0.16 * math.sin(p * 4 * math.pi) + 0.08 * math.sin(p * 6 * math.pi + 1) + 0.04 * math.sin(p * 10 * math.pi + 2)
  elseif name == "rainbow" then return 1, p * 360 % 360
  elseif name == "morse" then l = bits:byte(math.min(#bits, math.floor(p * #bits) + 1)) - 48 end
  return s.low / 100 + (1 - s.low / 100) * l
end

-- The three values asked for at `p`, before the curve and the balance.
function askedAt(p)
  local l, hue = shapeAt(p)
  if hue then return hsvToRgb(hue, 100, math.max(s.r, s.g, s.b)) end
  return s.r * l, s.g * l, s.b * l
end

local function asked()
  if force then return s.r * force, s.g * force, s.b * force end
  if not on then return 0, 0, 0 end
  return askedAt(phase)
end

-- What the LED is sent now.
function output()
  local r, g, b = asked()
  return toSend(r, 1), toSend(g, 2), toSend(b, 3)
end

-- How long between two sends, ms.
function sendGap() return math.max(s.resend == 30 and 0 or 1000 // s.resend, s.scr < 255 and DIM_GAP or 0) end

-- settings ------------------------------------------------------------------------

local function changed(sound_)
  saveAt = sys.millis() + 1000
  mvHist, histAt = {}, sys.millis() + 5000 -- the drain starts over
  drawAt = 0
  beep(sound_ or 700, 15)
end

local function setTiming()
  if not led.timing then return true end
  local ok, err = led.timing(s.t0h, s.t0l, s.t1h, s.t1l)
  if not ok then say("timing: " .. tostring(err), C.red) end
  return ok
end

-- The limit is back on: the color under it with the same hue, and usual bit times.
local function applyLimit()
  local most = math.max(s.r, s.g, s.b)
  if most > SAFE then
    for _, k in ipairs { "r", "g", "b" } do s[k] = (s[k] * SAFE + most // 2) // most end
  end
  hsv[3] = math.min(hsv[3], SAFE)
  for k in pairs(BITS) do s[k] = D[k] end
  setTiming()
end

-- A bit time's lowest and highest value. With the limit, what the datasheet asks for,
-- and the firmware's own.
local function timeRange(name)
  if s.limit then return 100, 2000 end
  return math.min(math.ceil(BITS[name][1] / 25) * 25, D[name]), BITS[name][2] // 25 * 25
end

local TOGGLE = { bal = true, curve = true, limit = true }

-- Changes a setting down (-1) or up (1); `fast` while the key is held.
function change(name, d, fast)
  if busy then say("the test is running", C.orange); return end
  local function move(v, by, lo, hi)
    local n = math.max(lo, math.min(hi, v + d * by))
    if n == v then buzz(); return v end
    changed(400 + math.floor(800 * (n - lo) / (hi - lo)))
    return n
  end
  local by = fast and 5 or 1
  if name == "msg" then
    typing = ""
  elseif name == "beeps" then
    beeps = not beeps
    changed(900)
  elseif TOGGLE[name] then
    s[name] = not s[name]
    if name == "limit" then
      if s.limit then say("up to 255: bright", C.red) else applyLimit() end
    end
    if s.kelvin > 0 then applyWhite() end
    changed(s[name] and 900 or 600)
  elseif name == "r" or name == "g" or name == "b" then
    s[name] = move(s[name], by, 0, top())
    s.kelvin = 0
    hsv[1], hsv[2], hsv[3] = rgbToHsv(s.r, s.g, s.b)
  elseif name == "hue" or name == "sat" or name == "val" then
    if name == "hue" then hsv[1] = (hsv[1] + d * by) % 360; changed()
    elseif name == "sat" then hsv[2] = move(hsv[2], by, 0, 100)
    else hsv[3] = move(hsv[3], by, 0, top()) end
    if name == "val" and s.kelvin > 0 then applyWhite(); return end
    s.kelvin = 0
    s.r, s.g, s.b = hsvToRgb(hsv[1], hsv[2], hsv[3])
  elseif name == "kelvin" then
    local n = s.kelvin == 0 and (d > 0 and 2000 or 0) or s.kelvin + d * 500
    if n > 10000 or n == s.kelvin then buzz(); return end
    s.kelvin = n < 2000 and 0 or n
    if s.kelvin > 0 then applyWhite() end
    changed()
  elseif name == "pat" then
    s.pat = (s.pat - 1 + d) % #SHAPES + 1
    s.round = math.max(s.round, shortest())
    phase = 0
    changed()
  elseif name == "round" then
    if s.pat == MORSE then s.dot = move(s.dot, by * 10, math.ceil(500 / MAX_FLASHES / 10) * 10, 500)
    else s.round = move(math.floor(s.round * 10 + 0.5), by, math.floor(shortest() * 10 + 0.5), 200) / 10 end
  elseif name == "low" then s.low = move(s.low, by, 0, 100)
  elseif name == "scr" then
    s.scr = move(s.scr, by, 1, 255)
    screen.brightness(s.scr)
    if s.scr < 255 then say("the LED loses power", C.orange) end
  elseif name == "resend" then
    for k, v in ipairs(RESENDS) do
      if v == s.resend then
        if RESENDS[k + d] then s.resend = RESENDS[k + d]; changed() else buzz() end
        return
      end
    end
  elseif BITS[name] then
    if not led.timing then say("needs firmware 0.25", C.orange); return end
    local was, lo, hi = s[name], timeRange(name)
    s[name] = move(was, 25, lo, hi)
    if s[name] == was then
      if not s.limit then say("more without LIMIT (l)", C.orange) end
    elseif not setTiming() then
      s[name] = was
      setTiming()
    end
  end
end

local function defaults()
  for k, v in pairs(D) do s[k] = v end
  hsv[1], hsv[2], hsv[3] = rgbToHsv(s.r, s.g, s.b)
  encode()
end

local function resetAll()
  if P.leave then P.leave() end
  defaults()
  on, phase, result, sends = true, 0, nil, 0
  screen.brightness(255)
  setTiming()
  changed(1200)
  say("reset")
end

-- battery -------------------------------------------------------------------------

function batteryMv()
  local v = sys.battery_mv and sys.battery_mv() or 0
  return v > 0 and v <= 5000 and v or nil -- else a bad read
end

function batteryAvg()
  if #mv == 0 then return nil end
  local sum = 0
  for _, v in ipairs(mv) do sum = sum + v end
  return sum / #mv
end

function drain() -- mV a minute since the last change, nil for its first minute
  if #mvHist < 7 then return nil end
  return (mvHist[#mvHist] - mvHist[1]) / ((#mvHist - 1) * 10 / 60)
end

local function readBattery(now)
  local v = batteryMv()
  if v then mv[mvAt] = v; mvAt = mvAt % 32 + 1 end
  if now >= histAt and #mv == 32 then
    histAt = now + 10000
    mvHist[#mvHist + 1] = batteryAvg()
    if #mvHist > 61 then table.remove(mvHist, 1) end
  end
end

-- files ---------------------------------------------------------------------------

-- Runs a file of the app and drops it again.
local function run(name, ...)
  local f = require(name)
  package.loaded[name] = nil
  return f(...)
end

-- True once the row is on the card.
function log(why)
  logAt = sys.millis() + LOG_EVERY_MS
  local ok = run("log", why)
  if ok then rows = rows + 1 else say("log: SD card error", C.red) end
  return ok
end

local function save()
  saveAt = nil
  if not run("store", true) then say("not saved: SD card error", C.red) end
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

local function header(now)
  screen.rect(0, 0, 240, 10, C.navy, true)
  text(text(2, 1, "LED", C.white) + 6, 1, P.title, C.yellow)
  local r, g, b = output()
  local right, color = string.format("#%02X%02X%02X %s", r, g, b, busy and "test" or on and SHAPES[s.pat] or "OFF"), C.green
  local limit, limitColor = s.limit and " LIMIT" or " max 64", s.limit and C.red or C.lgrey
  if s.scr < 255 then limit, limitColor = " DIM", C.orange end
  if now < msgUntil then right, color, limit = msg:sub(1, 30), msgColor, "" end
  local x = 238 - 6 * (#right + #limit)
  screen.rect(x - 13, 0, 253 - x, 10, C.navy, true) -- a long message goes over the title
  text(text(x, 1, right, color), 1, limit, limitColor)
  screen.circle(x - 7, 4, 3, vivid(asked()), true)
  screen.circle(x - 7, 4, 4, C.grey)
end

-- What the keys do on this page: key and word, a "!" before a red key.
local function footer()
  screen.rect(0, 125, 240, 10, C.darkred, true)
  local x = 2
  if typing then
    x = text(x, 126, "MORSE ", C.white)
    x = text(x, 126, typing .. "_", C.yellow) + 6
    x = tag(math.max(x, 130), 126, "ENT", C.yellow)
    text(x + 3, 126, typing == "" and "keep old" or "send", C.white)
    return
  end
  for red, key, word in ("!DEL reset|" .. P.foot .. "|TAB page"):gmatch("(!?)([^| !]+) ([^|]+)") do
    x = tag(x, 126, key, red == "" and C.yellow or C.red)
    x = text(x + 3, 126, word, C.white) + 4
  end
end

local function drawScreen(now)
  screen.clear(C.black)
  P.draw(now)
  if not P.title then return end -- HELP fills the screen
  header(now)
  footer()
end

-- The rows of the SET page, one a line (text takes less memory than tables):
-- shortcut keys|label|setting|note
ITEMS = [[
1q|RED|r|hold for fast
2w|GREEN|g|chip value
3e|BLUE|b|chip value
4r|HUE|hue|on the wheel
5t|SATURATION|sat|0 is white
6y|BRIGHT|val|brightest chip
7u|WHITE|kelvin|warm to cool
b|BALANCE|bal|evens the chips
g|CURVE|curve|how it dims
a|PATTERN|pat|7 of them
8i|ROUND|round|one time around
9o|LOWEST|low|how far it dims
m|MESSAGE|msg|in Morse code
0p|SCREEN|scr|LED needs 255
d|RESEND|resend|repeats color
zx|0 HIGH|t0h|chip: 220-380
cv|0 LOW|t0l|chip: 580-1000
fh|1 HIGH|t1h|chip: 580-1000
nj|1 LOW|t1l|chip: 580-1000
l|LIMIT|limit|max 64 a chip
k|SOUND|beeps|key beeps
]]
ITEM = "([^|\n]+)|([^|]+)|([^|]+)|([^\n]*)\n"
N_ITEMS = 21
FIRST_TIME = 16 -- the row of 0 HIGH, the first bit time

function itemName(n)
  for _, _, name in ITEMS:gmatch(ITEM) do
    n = n - 1
    if n == 0 then return name end
  end
end

-- keys ----------------------------------------------------------------------------

-- Arrow keys arrive as k.up.. with Fn, or as the plain ; . , / characters.
local ARROWS = { [";"] = "up", ["."] = "down", [","] = "left", ["/"] = "right" }

-- Changes `name` now, and on while the key is held.
function press(key, name, d)
  change(name, d)
  held, heldAt = { key, name, d }, sys.millis() + 400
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

local function typeKey(k, c)
  if k.enter then
    local word = typing:match("^ *(.-) *$")
    if word ~= "" then
      s.msg, s.pat, phase, on = word, MORSE, 0, true
      encode()
      changed(880)
    end
    typing = nil
  elseif k.tab then typing = nil
  elseif k.backspace or k.delete then typing = typing:sub(1, -2)
  elseif c and c:find("^[%w ]$") and #typing < 12 then typing = typing .. c:upper()
  else buzz() end
end

-- lifecycle -----------------------------------------------------------------------

function on_start()
  screen.buffered(true)
  if not led then
    screen.clear(C.black)
    text(4, 60, "LED Lab needs firmware 0.12 or newer", C.white)
    screen.show()
    return
  end
  collectgarbage("setpause", 120) -- clean up early: the firmware needs memory too
  defaults()
  run("store")
  encode()
  led.brightness(255) -- no scaling by the firmware: led.set() values go out as they are
  openPage(1)
  local now = sys.millis()
  logAt, histAt = now + LOG_EVERY_MS, now + 5000
end

function on_key(k)
  if not led then return end
  drawAt, held = 0, nil -- show the change at once
  local c = k.char and k.char:lower()
  if typing then typeKey(k, c); return end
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
  if c == " " then
    on = not on
    beep(on and 900 or 600)
  elseif k.enter then
    if log("mark") then
      say("log row " .. rows .. " written")
      beep(880, 200)
    end
  elseif P.title and c and c:find("^%w$") then -- not on HELP, which shows no settings
    local n = 0
    for keys, _, name in ITEMS:gmatch(ITEM) do
      n = n + 1
      local at = keys:find(c, 1, true)
      if at then
        cursor = n
        press(c, name, at == 1 and 1 or -1)
        return
      end
    end
  end
end

function on_frame(dt)
  if not led then return end
  local now = sys.millis()
  readBattery(now)
  phase = (phase + dt / roundMs()) % 1
  if P.tick then P.tick(now) end
  if held and now >= heldAt then
    if typing or not keys.down(held[1]) then held = nil
    else
      local name = held[2]
      if name ~= "pat" and name ~= "beeps" and not TOGGLE[name] then change(name, held[3], true) end
      heldAt = now + 70
    end
  end
  -- Sent again and again, not only when it changes: the LED forgets its color
  -- whenever its power is cut (screen off with G0, or a dim backlight).
  if now >= sendAt then
    led.set(output())
    sends, sendAt = sends + 1, now + sendGap()
  end
  if saveAt and now >= saveAt then save() end
  if now >= logAt and not busy then log("auto") end
  if now >= drawAt then
    drawScreen(now)
    screen.show()
    drawAt = now + (P.every or 100)
  end
end

function on_exit()
  if not led then return end
  if P and P.leave then P.leave() end
  if saveAt then save() end
end
