-- ESP-NOW Lab
-- version: 0.1
-- category: hardware
-- Short messages straight from the Cardputer to another Espressif board, with no router
-- (ADR 0052). The other end is a yellow display with the program in companions/yellow_display.
--
-- Tab switches pages: SET, LINK (both ends of the connection), SWEEP (every speed), WALK
-- (the signal from place to place), TALK (texts to the display), RAW (the last message), HELP.
-- On SET, up/down pick a row and left/right change it, or run it if it is a test (Fn or the
-- plain ; . , / keys). The letter keys are shortcuts that work on every page but TALK and
-- HELP, and move the cursor to their row:
--   1 / q  transmit power            2 / w  speed on the air (RATE)
--   3 / e  message size              4 / r  channel
--   t      with or without the radio's own answers and retries
--   n      the next device, if there are more
--   p      50 pings                  g      speed: one second as fast as it goes
--   k      key beeps
--   Space  ping (SWEEP: start the test; WALK: mark a place)
--   Del    reset everything          Enter  write a log row
--   ?      help for this page        (on HELP, arrows pick the page and the item)
-- On WALK, z starts over. On TALK every letter goes into the text and Enter sends it.
--
-- The app has the radio to itself: the Cardputer leaves your network while it runs, and
-- comes back when it closes. The channels (1 to 11) and the power (up to 20 dBm) are what the
-- firmware allows. Messages are not encrypted.
--
-- Log rows (Enter, the tests, and every 60 s) go to log_b<boot>.csv in the app's data
-- folder: numbers only, no addresses and no texts.
--
-- Memory: Wi-Fi takes a lot, so as in Wi-Fi Lab there is no screen buffer (paint.lua draws
-- only what changes), and only the page on screen is loaded (page_*.lua, and log.lua, help_*
-- when needed) and dropped again. What the files share is global here, and only here;
-- link.lua adds the messages and the tests. A page is a table: title, foot (its keys), draw(),
-- and if it needs them key(k, c, arrow) (true: used), tick(now) each frame, enter() and leave().
-- Pages draw with text() and box() only.

C = {
  white = screen.WHITE, black = screen.BLACK, navy = screen.NAVY,
  yellow = screen.rgb(255, 255, 0), red = screen.rgb(255, 64, 64), orange = screen.rgb(255, 165, 0),
  grey = screen.rgb(128, 128, 128), lgrey = screen.rgb(170, 170, 170), green = screen.rgb(64, 224, 96),
  darkred = screen.rgb(72, 16, 16), dim = screen.rgb(73, 73, 85), cyan = screen.rgb(0, 255, 255),
  pink = screen.rgb(255, 130, 200), blue = screen.rgb(110, 170, 255),
}

-- dBm: every step the radio has (ADR 0046).
TXS = { 2, 5, 7, 8.5, 11, 13, 14, 15, 16.5, 18, 20 }
-- Mbit/s, slow to fast: the name espnow.send() takes, and Espressif's code for it, which tells
-- the other end at what speed to answer. "65n" is 802.11n, the others are b (1, 2, 5.5, 11) and g.
RATES = { "1", "2", "5.5", "6", "11", "12", "24", "36", "54", "65n" }
CODES = { 0, 1, 2, 11, 3, 10, 9, 13, 12, 23 }
SIZES = { 20, 50, 100, 250, 500, 1000, 1470 } -- bytes a message; over 250 needs ESP-NOW 2 at both ends
CHANNELS = 11
local LOG_EVERY_MS = 60000

-- What the app starts with, and Del goes back to.
D = { tx = #TXS, rate = 1, size = 4, channel = 1, acks = true }
s = {}                             -- the settings: places in the lists, the channel, and acks
beeps = true
cursor = 1                         -- the row on SET
rows, keyCount = 0, 0
helpAt, helpItem = 1, 1            -- HELP: what it shows
busy = false                       -- SWEEP runs
sweep = nil                        -- SWEEP's steps
walk = { n = 0, marks = {} }
lines, typed = {}, ""              -- TALK: { who, text, state }, and the line being typed

local ORDER = { "set", "link", "sweep", "walk", "talk", "raw", "help" }
local page, P = 1, nil             -- its number in ORDER, and its table
local backTo                       -- the page that ? was pressed on
local msg, msgColor, msgUntil = "", C.white, 0
local held, heldAt = nil, 0        -- the key that repeats: { key name, setting, direction }
local drawAt, logAt = 0, 0
local mv, mvAt = {}, 1             -- the last 32 good battery readings

require("paint")
package.loaded.paint = nil

-- sound and messages --------------------------------------------------------------

function beep(freq, ms) if beeps then sound.tone(freq, ms or 30) end end
function buzz() beep(160, 120) end
local function blip(n, last) beep(400 + 1200 * (n - 1) // math.max(1, last - 1), 25) end

function redraw() drawAt = 0 end
-- Shows a message in the header for 4 s.
function say(str, color) msg, msgColor, msgUntil, drawAt = str, color or C.white, sys.millis() + 4000, 0 end

function failed(what, err)
  say(what .. ": " .. tostring(err), C.orange)
  buzz()
end

require("link")
package.loaded.link = nil

-- readings and files ----------------------------------------------------------------

function batteryAvg()
  if #mv == 0 then return nil end
  local sum = 0
  for _, v in ipairs(mv) do sum = sum + v end
  return sum / #mv
end

-- True once the row is on the card.
function log(why, extra)
  logAt = sys.millis() + LOG_EVERY_MS
  local ok = require("log")(why, extra)
  package.loaded.log = nil
  if not ok then say("log: SD card error", C.red); return false end
  rows = rows + 1
  return true
end

-- drawing (Font0 is 6 x 8; 40 characters a line) -------------------------------------

function tag(x, y, str, bg)
  box(x, y - 1, #str * 6 + 1, 9, bg)
  text(x + 1, y, str, C.black)
  return x + #str * 6 + 1
end

function rule(y) box(0, y, 240, 1, C.dim) end
function onOff(v) return v and "on" or "off" end
function colorOf(dbm) return dbm >= -67 and C.green or dbm >= -80 and C.yellow or C.red end

local function header()
  box(0, 0, 240, 10, C.navy)
  local str, color = msg:sub(1, 30), msgColor
  if str == "" then
    local volts = batteryAvg()
    str, color = volts and string.format("%.0f mV", volts) or "", C.green
  end
  local x = text(2, 1, "ESP-NOW", C.white)
  if #str < 26 then text(x + 6, 1, P.title, C.yellow) end
  text(238 - 6 * #str, 1, str, color)
end

-- What the keys do on this page: key and word, a "!" before a red key.
function footer(keys)
  box(0, 125, 240, 10, C.darkred)
  local x = 2
  for red, key, word in keys:gmatch("(!?)([^| !]+) ([^|]+)") do
    x = tag(x, 126, key, red == "" and C.yellow or C.red)
    x = text(x + 3, 126, word, C.white) + 4
  end
end

local function draw()
  P.draw()
  if P.title then -- HELP fills the screen
    header()
    footer((P.types and "" or "!DEL reset|") .. P.foot .. "|TAB page")
  end
end

local function show() paint(draw, screen.overdrawn()) end

-- settings ------------------------------------------------------------------------

-- The rows of the SET page, one a line (text takes less memory than tables):
-- shortcut keys|label|setting|note (page_set.lua has the notes that change)
ITEMS = [[
1q|TX POWER|tx|how loud it is
2w|RATE|rate|speed on the air
3e|SIZE|size|of a message
4r|CHANNEL|channel|both move there
t|ANSWERS|acks|and retries
n|DEVICE|peer|who is there
p|PING|ping|50 round trips
g|SPEED|speed|for one second
k|SOUND|beeps|key beeps
]]
ITEM = "([^|\n]+)|([^|]+)|([^|]+)|([^\n]*)\n"
N_ITEMS = 9

function itemName(n)
  for _, _, name in ITEMS:gmatch(ITEM) do
    n = n - 1
    if n == 0 then return name end
  end
end

local LISTS = { tx = TXS, rate = RATES, size = SIZES }
local TESTS = { ping = startPings, speed = startSpeed, peer = nextPeer }

-- Changes a setting down (-1) or up (1), or runs a test. True if there may be more to come.
function change(name, d)
  drawAt = 0
  if TESTS[name] then TESTS[name]()
  elseif name == "beeps" then
    beeps = not beeps
    beep(900)
  elseif testRuns() then say("the test is running", C.orange); buzz()
  elseif name == "acks" then
    s.acks = not s.acks
    forgetTests()
    beep(s.acks and 900 or 600, 60)
  else
    local last, n = name == "channel" and CHANNELS or #LISTS[name], s[name] + d
    if name == "size" and SIZES[n] and SIZES[n] > longest() then
      say("the other end takes " .. longest(), C.orange)
      buzz()
    elseif n < 1 or n > last then buzz()
    elseif name == "channel" and not moveTo(n) then buzz()
    elseif name == "tx" and not setPower(n) then buzz()
    else
      s[name] = n
      forgetTests()
      blip(n, last)
      return true
    end
  end
  return false
end

local function resetAll()
  if busy then P.leave() end
  stopTest()
  if s.channel ~= D.channel then moveTo(D.channel) end
  for k, v in pairs(D) do s[k] = v end
  setPower(s.tx)
  forgetTests()
  beeps = true
  say("everything is reset")
  beep(1200, 200)
end

-- keys ----------------------------------------------------------------------------

-- Arrow keys arrive as k.up.. with Fn, or as the plain ; . , / characters.
local ARROWS = { [";"] = "up", ["."] = "down", [","] = "left", ["/"] = "right" }
-- With Shift a key gives another character. The shortcuts go by the key.
local SHIFTED = { ["!"] = "1", ["@"] = "2", ["#"] = "3", ["$"] = "4" }

-- Changes `name` now, and on while the key is held.
local function press(key, name, d)
  if change(name, d) and LISTS[name] then held, heldAt = { key, name, d }, sys.millis() + 400 end
end

-- What the arrows do on SET.
function pick(arrow)
  if arrow == "up" or arrow == "down" then
    cursor = (cursor - 1 + (arrow == "up" and -1 or 1)) % N_ITEMS + 1
    beep(700 + 40 * cursor, 15)
  elseif arrow then
    press(arrow, itemName(cursor), arrow == "right" and 1 or -1)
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
  local err
  if not espnow or not screen.overdrawn then err = "It needs newer firmware (Settings, Check for updates)."
  else
    collectgarbage("setpause", 120) -- clean up early: the firmware needs memory too
    for k, v in pairs(D) do s[k] = v end
    local ok, why = espnow.start(s.channel)
    if not ok then err = "The radio did not start: " .. tostring(why) end
  end
  if err then
    screen.clear(C.black)
    screen.text(4, 50, "ESP-NOW Lab can't run.", C.white, 1)
    for k = 1, #err, 38 do screen.text(4, 64 + k // 38 * 10, err:sub(k, k + 37), C.lgrey, 1) end
    return
  end
  setPower(s.tx)
  openPage(1)
  logAt = sys.millis() + LOG_EVERY_MS
end

function on_key(k)
  if not P then return end
  keyCount = keyCount + 1
  drawAt, held = 0, nil -- show the change at once
  local c = k.char and k.char:lower()
  local arrow = k.up and "up" or k.down and "down" or k.left and "left" or k.right and "right" or (c and ARROWS[c])
  if k.tab then
    helpAt, helpItem = 1, 1 -- HELP opens on its cheat sheet
    openPage(backTo or page % #ORDER + 1)
    backTo = nil
    beep(700, 15)
    return
  end
  if P.key and P.key(k, c, arrow) then return end
  if k.backspace or k.delete then resetAll(); return end
  if c == "?" and P.title then
    backTo, helpAt, helpItem = page, page + 2, 1 -- the help pages are the cheat sheet, START HERE and then these
    openPage(#ORDER)
    return
  end
  if k.space or c == " " then startPings()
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
        press(c, name, at == 1 and 1 or -1)
        return
      end
    end
  end
end

function on_frame()
  if not P then return end
  local now = sys.millis()
  local v = sys.battery_mv() or 0
  if v > 0 and v < 5000 then mv[mvAt] = v; mvAt = mvAt % 32 + 1 end
  linkTick(now)
  if held and now >= heldAt then
    if keys.down(held[1]) and change(held[2], held[3]) then heldAt = now + 150 else held = nil end
  end
  if P.tick then P.tick(now) end
  if now >= logAt and not busy then log("auto") end
  if msg ~= "" and now >= msgUntil then msg, drawAt = "", 0 end
  if now >= drawAt then
    drawAt = now + 1000
    show()
  end
end

function on_exit()
  if P and P.leave then P.leave() end
end
