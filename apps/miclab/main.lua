-- Mic Lab
-- version: 0.2
-- category: hardware
-- Try the built-in microphone by hand: the audio chip's settings on keys, how
-- loud it is, the wave, its spectrum, what each gain can hear, the raw samples and
-- registers, and short recordings to listen to (ADR 0042).
--
-- Tab switches pages: SET, LEVEL, WAVE, SPECTRUM, WATERFALL, GAIN, RAW, REC,
-- HELP. On SET, up/down pick a row and left/right change it (Fn or the plain
-- ; . , / keys). The letter keys are shortcuts that work on every page and move
-- the cursor to their row:
--   1 / q  microphone gain           2 / w  scale (the chip's coarse gain)
--   3 / e  volume (its fine gain)    4 / r  samples per second
--   h      low cut                   5 / t, 6 / y  its two chip values
--   a      auto gain                 7 / u, 8 / i, 9 / o  its limits and speed
--   g      noise gate                b      how long it waits
--   l      low power                 f      A-weighting or flat
--   c / v  match a real sound meter  k      key beeps
--   Space  microphone off and on (GAIN: the test; REC: record)
--   z      starts MAX, AVG, MIN and the red marks over
--   Del    reset everything          Enter  write a log row
--   ?      help for this page        (on HELP, arrows pick the page and the item)
-- On REC: Space records and stops, Enter plays and stops, n plays quiet clips
-- louder or as they are, Del erases one clip, z all. Both ask first.
--
-- Loudness is worked out, not measured: the microphone gives -38 dBV at 94 dB, the
-- chip is full at 1 V, so dB = dBFS + 132 - gain. MATCH corrects it.
--
-- The speaker and the microphone share pins, so a key beep or a clip stops the
-- microphone, and it needs about a second to come back.
--
-- Log rows (Enter, the gain test, and every 60 s) hold numbers, never sound. They
-- go to log_b<boot>.csv in the app's data folder, which file sync uploads. Clips go to
-- /mic_clips on the SD card, which it doesn't.
--
-- Memory: with the microphone on there is little left, so only the page on screen is
-- loaded (page_*.lua, log.lua, help_*) and dropped again. What the pages share is global
-- here, and only here. A page is a table: title, foot (its keys), draw(now), and
-- if it needs them every (ms between frames), key(k, c, arrow) (true: used),
-- read() with each reading, tick(now) each frame, zero(), set(name) after a setting,
-- changed(was) after a new state, enter(), leave() and reset().

C = {
  white = screen.WHITE, black = screen.BLACK, navy = screen.NAVY,
  yellow = screen.rgb(255, 255, 0), red = screen.rgb(255, 64, 64), orange = screen.rgb(255, 165, 0),
  grey = screen.rgb(128, 128, 128), lgrey = screen.rgb(170, 170, 170), green = screen.rgb(64, 224, 96),
  darkred = screen.rgb(72, 16, 16), dim = screen.rgb(73, 73, 85), cyan = screen.rgb(0, 255, 255),
  pink = screen.rgb(255, 130, 200), blue = screen.rgb(110, 170, 255),
}

D = { gain = 24, scale = 24, volume = 0, rate = 16000, low_cut = true, cut1 = 12, cut2 = 10, auto = false,
  auto_max = 11, auto_min = 7, auto_step = 5, gate = -1, gate_wait = 0, low_power = false }
local RATES = { 8000, 11025, 16000, 22050, 32000, 44100, 48000 }
AUTO_DB = { -30.1, -24.1, -20.6, -18.1, -16.1, -14.5, -13.2, -12.0, -11.0, -10.1, -9.3, -8.5, -7.8, -7.2, -6.6, -6.0 }
GATE_DB = { -96, -90, -84, -78, -72, -66, -60, -54, -51, -48, -45, -42, -39, -36, -33, -30 }
HIST = 118                -- LEVEL: readings kept, over a minute
local LOG_EVERY_MS = 60000

local ORDER = { "set", "level", "wave", "spec", "fall", "gain", "raw", "rec", "help" }
local page, P = 1, nil    -- its number in ORDER, and its table
cursor = 1                -- the row picked on SET
local msg, msgColor, msgUntil = "", C.white, 0
local on, why = false, ""
helpAt, helpItem = 1, 1   -- HELP: what it shows
local backTo              -- the page that ? was pressed on
s, st, lv = D, { state = "off", name = "", error = "" }, nil -- settings, status, newest level
cal, weight, beeps = 0, true, false
louder, volume = true, 60 -- REC: how clips are played
every, mark, floorDb = 1, 12, -92 -- WAVE: samples per dot; SPECTRUM: the marked band; WATERFALL: black, dBFS
busy, result = false, nil -- GAIN: a test runs, and the last one's result
clipped = 0
hist, hAt = {}, 0
vmin, vmax, vsum, vn = nil, nil, 0, 0
local hSum, hN, hNext = 0, 0, 0
local rows, logAt, readAt, drawAt = 0, 0, 0, 0

-- sound and messages --------------------------------------------------------------

function beep(freq, ms) if beeps then sound.tone(freq, ms or 30) end end
function buzz() beep(160, 120) end

-- Shows a message in the header for 4 s; none clears it.
function say(text, color)
  msg, msgColor, msgUntil = text or "", color or C.white, text and sys.millis() + 4000 or 0
end

-- settings ------------------------------------------------------------------------

function zero()
  hist, hAt, hSum, hN, hNext = {}, 0, 0, 0, 0
  vmin, vmax, vsum, vn, clipped = nil, nil, 0, 0, 0
  if P and P.zero then P.zero() end
end

function push(name, value)
  if busy then say("the test is running", C.orange); return false end
  local ok, err = mic.set(name, value)
  if not ok then
    say(name .. ": " .. tostring(err), C.red)
    buzz()
    return false
  end
  s = mic.settings()
  if P.set then P.set(name) end
  if name ~= "gate" and name ~= "gate_wait" then hist, hAt = {}, 0 end
  beep(700)
  return true
end

local function step(name, d, by, lo, hi)
  local v = math.max(lo, math.min(hi, s[name] + d * by))
  if v == s[name] then buzz() else push(name, v) end
end

local function changeRate(d)
  for k, r in ipairs(RATES) do
    if r == s.rate then
      if RATES[k + d] then push("rate", RATES[k + d]) else buzz() end
      return
    end
  end
end

-- All gains together; the chip's scale is made for 24 dB, so that counts as none.
function totalGain() return s.gain + s.scale - 24 + s.volume end
-- The loudness of a level, or nil while the chip changes the gain by itself.
function loudness(dbfs) return not s.auto and dbfs + 132 - totalGain() + cal or nil end

local function start()
  local ok, err = mic.start()
  on, why = ok and true or false, tostring(err or "")
  if on then s, st = mic.settings(), mic.status() end
  lv = nil
  zero()
end

local function resetAll()
  if P.reset then P.reset() end
  mic.stop()
  cal, weight, busy, result = 0, true, false, nil
  every, mark, floorDb = 1, 12, -92
  start()
  if on then say("reset") end
end

-- log -----------------------------------------------------------------------------

-- True once the row is on the card. `l` is a reading as from mic.level().
function log(why_, l)
  logAt = sys.millis() + LOG_EVERY_MS
  local ok = require("log")(why_, l)
  package.loaded.log = nil
  if ok then rows = rows + 1 else say("log: SD card error", C.red) end
  return ok
end

-- readings ------------------------------------------------------------------------

local function takeLevel(now)
  local v = mic.level()
  if not v then return end
  lv = v
  clipped = clipped + v.clipped
  local loud = loudness(weight and v.weighted or v.rms)
  v.loud = loud
  if not loud then return end
  local power = 10 ^ (loud / 10)
  vmin, vmax = math.min(vmin or loud, loud), math.max(vmax or loud, loud)
  vsum, vn = vsum + power, vn + 1
  hSum, hN = hSum + power, hN + 1
  if now >= hNext then
    hNext = now + 60000 // HIST
    hAt = hAt % HIST + 1
    hist[hAt] = math.floor(100 * math.log(hSum / hN, 10))
    hSum, hN = 0, 0
  end
end

local function read(now)
  local was = st.state
  st = mic.status()
  if was ~= st.state and not (P.changed and P.changed(was)) and st.error ~= "" then say(st.error, C.red) end
  if st.state == "listening" or st.state == "recording" then takeLevel(now) end
  if P.read then P.read() end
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
function khz(rate) return string.format("%gk", rate / 1000) end
function kiloHz(hz) return hz < 1 and "0" or string.format("%.3gk", hz / 1000) end

local NOTES = { "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B" }
function note(hz)
  local n = 69 + 12 * math.log(hz / 440, 2)
  local k = math.floor(n + 0.5)
  return string.format("%s%d %+dc", NOTES[k % 12 + 1], k // 12 - 1, math.floor((n - k) * 100 + 0.5))
end

-- The microphone has nothing to show: says why.
function nothing(y)
  screen.text(18, y, st.state == "starting" and "Starting..." or st.state == "paused" and "Microphone off" or "No reading", C.lgrey, 2)
  if st.state == "paused" then text(18, y + 24, "Space switches it on.", C.white) end
end

local function stateText()
  if st.state == "recording" then return "RECORDING", C.red end
  if st.state == "playing" or st.state == "paused" then return "MIC OFF", C.orange end
  if st.state == "starting" then return "starting", C.orange end
  if st.silent then return "NO SOUND FROM CHIP", C.red end
  if s.auto then return "auto gain " .. khz(s.rate), C.green end
  local loud = lv and lv.loud
  return string.format("%s dB%s %+gdB %s", loud and string.format("%.0f", loud) or "-", weight and "A" or "", totalGain(), khz(s.rate)), C.green
end

local function header(now)
  screen.rect(0, 0, 240, 10, C.navy, true)
  local x = text(2, 1, "MIC", C.white)
  text(x + 6, 1, P.title, C.yellow)
  local right, color = stateText()
  if now < msgUntil then right, color = msg:sub(1, 36), msgColor end
  x = 238 - 6 * #right
  screen.rect(x - 13, 0, 253 - x, 10, C.navy, true) -- a long message goes over the title
  text(x, 1, right, color)
  local off = st.state == "playing" or st.state == "paused"
  screen.circle(x - 7, 4, 3, off and C.grey or C.red, true)
end

-- What the keys do on this page: key and word, a "!" before a red key.
local function footer()
  screen.rect(0, 125, 240, 10, C.darkred, true)
  local list = type(P.foot) == "function" and P.foot() or "!DEL reset|" .. P.foot .. "|TAB page"
  local x = 2
  for red, key, word in list:gmatch("(!?)([^| !]+) ([^|]+)") do
    x = tag(x, 126, key, red == "" and C.yellow or C.red)
    x = text(x + 3, 126, word, C.white) + 4
  end
end

local function drawNone()
  screen.text(18, 14, "No microphone", C.red, 2)
  text(12, 44, "It didn't start:", C.lgrey)
  text(12, 56, why, C.orange)
  local x = tag(12, 108, "DEL", C.red)
  text(x + 4, 108, "try again", C.white)
end

local function drawScreen(now)
  screen.clear(C.black)
  if not P.title then P.draw(); return end -- HELP fills the screen
  if not on then drawNone(); return end
  P.draw(now)
  header(now)
  footer()
end

-- The rows of the SET page, one a line (text takes less memory than tables):
-- shortcut keys|label|setting|step|lowest|highest|note
ITEMS = [[
1q|MIC GAIN|gain|3|0|30|amp, 3 dB steps
2w|SCALE|scale|6|0|42|chip, 6 dB step
3e|VOLUME|volume|0.5|-95.5|32|chip, 0.5 dB
4r|RATE|rate|1|1|7|
h|LOW CUT|low_cut||||removes rumble
5t|CUT ST 1|cut1|1|0|31|chip value 0-31
6y|CUT ST 2|cut2|1|0|31|chip value 0-31
a|AUTO GAIN|auto||||chip sets level
7u|AUTO MAX|auto_max|1|0|15|loudest target
8i|AUTO MIN|auto_min|1|0|15|quietest target
9o|AUTO STEP|auto_step|1|0|15|samples/0.25 dB
g|GATE|gate|1|-1|15|mute if quieter
b|GATE WAIT|gate_wait|1|0|15|before muting
l|LOW POWER|low_power||||amp and ADC
f|WEIGHTING|weight||||A: like the ear
cv|MATCH|cal|1|-30|30|to a real meter
k|SOUND|beeps||||beeps stop mic
]]
ITEM = "([^|\n]+)|([^|]+)|([^|]+)|([^|]*)|([^|]*)|([^|]*)|([^\n]*)\n"
N_ITEMS = 17

-- keys ----------------------------------------------------------------------------

-- Changes row `n` of the SET page: down (-1) or up (1).
function change(n, d)
  if busy then say("the test is running", C.orange); return end
  local k, name, by, lo, hi = 0, nil, nil, nil, nil
  for _, _, name_, by_, lo_, hi_ in ITEMS:gmatch(ITEM) do
    k = k + 1
    if k == n then name, by, lo, hi = name_, tonumber(by_), tonumber(lo_), tonumber(hi_) end
  end
  if name == "weight" then weight = not weight; zero(); beep(700)
  elseif name == "cal" then cal = math.max(lo, math.min(hi, cal + d)); zero(); beep(700)
  elseif name == "beeps" then beeps = not beeps; beep(900, 60)
  elseif name == "rate" then changeRate(d)
  elseif by then step(name, d, by, lo, hi)
  else push(name, not s[name]) end
end

-- Arrow keys arrive as k.up.. with Fn, or as the plain ; . , / characters.
local ARROWS = { [";"] = "up", ["."] = "down", [","] = "left", ["/"] = "right" }

local function openPage(n)
  if P and P.leave then P.leave() end
  local name = "page_" .. ORDER[n]
  page, P = n, nil
  collectgarbage() -- the old page goes before the new one comes
  P = require(name)
  package.loaded[name] = nil -- kept only by P
  if P.enter then P.enter() end
end

local function hold_()
  local pause = st.state ~= "paused"
  local ok, err = mic.pause(pause)
  if not ok then say(tostring(err), C.red) end
  if pause then lv = nil end
  st = mic.status()
end

-- lifecycle -----------------------------------------------------------------------

function on_start()
  screen.buffered(true)
  if not mic then
    screen.clear(C.black)
    text(4, 60, "Mic Lab needs firmware 0.24 or newer", C.white)
    screen.show()
    return
  end
  collectgarbage("setpause", 120) -- clean up early: the firmware needs memory too
  openPage(1)
  start()
  logAt = sys.millis() + LOG_EVERY_MS
end

function on_key(k)
  if not mic then return end
  drawAt = 0 -- show the change at once
  local c = k.char and k.char:lower()
  local arrow = k.up and "up" or k.down and "down" or k.left and "left" or k.right and "right" or (c and ARROWS[c])
  if (on or not P.title) and P.key and P.key(k, c, arrow) then return end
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
  if not on then return end
  if c == " " then
    hold_()
  elseif k.enter then
    if log("mark", lv) then
      say("log row " .. rows .. " written")
      beep(880, 200)
    end
  elseif c == "z" then
    zero()
    say("starts over")
  elseif c and c:find("%w") then
    local n = 0
    for keys in ITEMS:gmatch(ITEM) do
      n = n + 1
      local at = keys:find(c, 1, true)
      if at then
        cursor = n
        if c == "g" then push("gate", s.gate < 0 and 6 or -1) -- on at -60 dB
        elseif c == "b" then push("gate_wait", (s.gate_wait + 1) % 16)
        else change(n, at == 1 and 1 or -1) end
      end
    end
  end
end

function on_frame()
  if not mic then return end
  local now = sys.millis()
  if on then
    if now >= readAt and not busy then
      readAt = now + 100
      read(now)
    end
    if P.tick then P.tick(now) end
    if st.state == "listening" and lv and now >= logAt then log("auto", lv) end
  end
  if now >= drawAt then
    drawScreen(now)
    screen.show()
    drawAt = now + (P.every or 100)
  end
end

function on_exit()
  if mic and on then mic.stop() end
end
