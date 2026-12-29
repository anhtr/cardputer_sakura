-- Wi-Fi Lab
-- version: 0.3
-- category: hardware
-- network: https
-- Change the Wi-Fi radio's settings by hand and see what each does to the signal, the
-- speed and the battery (issue #52, ADR 0034).
--
-- Tab switches pages: SET, LINK, SWEEP (the lowest transmit power that works), POWER (what
-- each setting costs the battery, all tests in one run with the screen off), NETWORKS, WALK (the signal from place to place), RAW, HELP.
-- On SET, up/down pick a row and left/right change
-- it, or run it if it is a test (Fn or the plain ; . , / keys). The letter keys are
-- shortcuts that work on every page and move the cursor to their row:
--   o      radio off and on          1 / q  transmit power
--   2 / w  power save                3 / e  listen interval (counts with power save max)
--   4 / r  protocol: b, bg, bgn      5 / t  bandwidth: 20 or 40 MHz
--   d      load: a 64 KB download over and over
--   s      scan for networks         p      ping the router 20 times, then time github.com
--   g      speed: download 256 KB from Ubuntu's public file server
--   l      limit break               k      key beeps
--   Space  ping, as p (SWEEP and POWER: start the test; WALK: mark a place)
--   Del    reset everything (the radio restarts)     Enter  write a log row
--   ?      help for this page        (on HELP, arrows pick the page and the item)
-- On NETWORKS and POWER, up/down pick a line; on POWER, left/right pick how many tries. On
-- WALK, z starts over. Space stops SWEEP, and any key stops POWER.
-- Held down, 1 / q and 3 / e go on. The listen interval, protocol and bandwidth are agreed
-- with the router when joining, so the app joins again REJOIN_MS after the last change.
--
-- LIMIT on keeps the listen interval to 10 beacons: a router may drop a device that sleeps
-- longer. There is no limit to lift on the transmit power: 20 dBm (0.1 W) is the most the
-- radio gives (ADR 0046).
--
-- The drain starts over when a setting changes, so it reads "since the change". Log rows
-- (Enter, the tests, and every 60 s) go to log_b<boot>.csv in the app's data folder. No setting is
-- saved: leaving the app (Fn+Esc) restarts the radio with the firmware's own.
--
-- Memory: Wi-Fi takes a lot, and 52 to 62 KB are free with the app open. So there is no
-- screen buffer (paint.lua draws only what changes), and only the page on screen is
-- loaded (page_*.lua, and log.lua, help_* when needed) and dropped again. What the files
-- share is global here, and only here. A page is a table: title, foot (its keys),
-- draw(), and if it needs them key(k, c, arrow) (true: used), tick(now) each frame, enter()
-- and leave(). Pages draw with text() and box() only. A test that runs on a page sets
-- `busy`: the load and the minute's log row wait, and leave() stops it.

C = {
  white = screen.WHITE, black = screen.BLACK, navy = screen.NAVY,
  yellow = screen.rgb(255, 255, 0), red = screen.rgb(255, 64, 64), orange = screen.rgb(255, 165, 0),
  grey = screen.rgb(128, 128, 128), lgrey = screen.rgb(170, 170, 170), green = screen.rgb(64, 224, 96),
  darkred = screen.rgb(72, 16, 16), dim = screen.rgb(73, 73, 85), cyan = screen.rgb(0, 255, 255),
  pink = screen.rgb(255, 130, 200), blue = screen.rgb(110, 170, 255),
}

-- dBm: every step the radio has. It rounds what lies between down to one of these
-- (ESP-IDF 5.5, esp_wifi_set_max_tx_power).
TXS = { 2, 5, 7, 8.5, 11, 13, 14, 15, 16.5, 18, 20 }
PSS = { "none", "min", "max" }
LISTENS = { 1, 2, 3, 5, 10, 20, 50, 100 } -- beacons, about 0.1 s each
PROTOS = { "b", "bg", "bgn" }
BWS = { 20, 40 }
PINGS = 20
local LISTEN_SAFE = 5    -- 10 beacons: longer needs the limit break
local REJOIN_MS = 700
-- Plain http, and so not from GitHub: https takes about 63 KB more while it runs, which this
-- app does not leave free, so it always failed (ADR 0047). The file is 1.8 MB and does not
-- change (Ubuntu 24.04's list of packages), so speeds can be compared. It is thrown away.
local SPEED_URL = "http://archive.ubuntu.com/ubuntu/dists/noble/main/binary-amd64/Packages.gz"
local SPEED_BYTES = 256 * 1024
LOAD_BYTES = 64 * 1024
local LOG_EVERY_MS = 60000

-- The firmware's settings, read from the radio each time it comes on.
D = { tx = #TXS, ps = 2, listen = 3, proto = 3, bw = 2, load = false, limit = false }
s = {}                             -- the settings, as places in the lists above
beeps = true
cursor = 1                         -- the row on SET
info, temp = { on = false, connected = false }, nil -- wifi.info(), and the chip's temperature
nets, scanning = nil, false
ping, burst = nil, nil             -- the last pings summed up; the ones running, ms or false each
dnsMs, tcpMs, speed = nil, nil, nil -- speed: { kbps, head_ms }
loadN, loadBytes, loadMs = 0, 0, 0
-- The signal since the last log row, read once a second: seconds with the radio on and with
-- a link, and the RSSI over those.
win = { on = 0, up = 0, sum = 0 }
rows, keyCount = 0, 0
helpAt, helpItem = 1, 1            -- HELP: what it shows
busy = false                       -- a test runs on SWEEP or POWER
putBack = nil                      -- settings for when the radio comes on (POWER turns it off and on)
dark = false                       -- POWER has the screen off: nothing is drawn
-- What pages leave behind for when they open again: SWEEP's steps, POWER's results (for each
-- test the drop of every try), its number of tries (as a place in a list) and of runs, the
-- picked network and the walk.
sweep, results, tries, powerRuns, netAt = nil, {}, 2, 0, 1
walk = { n = 0, marks = {} }

local ORDER = { "set", "link", "sweep", "power", "nets", "walk", "raw", "help" }
local page, P = 1, nil             -- its number in ORDER, and its table
local backTo                       -- the page that ? was pressed on
local msg, msgColor, msgUntil = "", C.white, 0
local held, heldAt = nil, 0        -- the key that repeats: { key name, setting, direction }
local rejoinAt, loadAt = nil, 0
local changedAt = 0                -- the last setting change
local drawAt, readAt, logAt = 0, 0, 0
local mv, mvAt = {}, 1             -- the last 32 good battery readings
local mvHist, histAt = {}, 0       -- one average every 10 s, the last 10 minutes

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

-- settings ------------------------------------------------------------------------

local function indexOf(list, v)
  for k, x in ipairs(list) do if x == v then return k end end
end

local function nearest(list, v)
  local best = 1
  for k, x in ipairs(list) do if math.abs(x - v) < math.abs(list[best] - v) then best = k end end
  return best
end

-- The drain and the load start over, with readings taken after the change only.
function settingChanged()
  changedAt = sys.millis()
  mv, mvAt, mvHist, histAt = {}, 1, {}, changedAt + 5000
  loadN, loadBytes, loadMs = 0, 0, 0
end

-- The radio came on: its settings are the firmware's.
local function radioStarted()
  D.tx = nearest(TXS, info.tx_dbm or 20)
  D.ps = indexOf(PSS, info.power_save) or D.ps
  D.listen = nearest(LISTENS, info.listen_interval or 3)
  D.proto = indexOf(PROTOS, info.protocol) or D.proto
  D.bw = indexOf(BWS, info.bandwidth) or D.bw
  for _, name in ipairs { "tx", "ps", "listen", "proto", "bw" } do s[name] = D[name] end
end

-- Radio settings to set, by name.
function applyRadio(t)
  for name, n in pairs(t) do if s[name] ~= n then setRadio(name, n) end end
end

local function readRadio()
  local was = info.on
  info = wifi.info()
  if info.on and not was then
    radioStarted()
    local t = putBack or {}
    putBack = nil
    applyRadio(t)
  end
  -- The firmware joining by itself (the link was lost) puts the listen interval back.
  if info.on and info.listen_interval then s.listen = nearest(LISTENS, info.listen_interval) end
end

local function forget() -- what was measured with the radio as it was
  nets, scanning, ping, burst, dnsMs, tcpMs, speed, rejoinAt, putBack = nil, false, nil, nil, nil, nil, nil, nil, nil
end

-- What each radio setting is: its list, the call, and whether the router must hear of it.
local RADIO = {
  tx = { TXS, "tx_power" }, ps = { PSS, "power_save" }, listen = { LISTENS, "listen_interval", true },
  proto = { PROTOS, "protocol", true }, bw = { BWS, "bandwidth", true },
}

function setRadio(name, n)
  local r = RADIO[name]
  local ok, err = wifi[r[2]](r[1][n])
  if not ok then failed(name == "ps" and "power save" or r[2]:gsub("_", " "), err); return false end
  s[name] = n
  if r[3] then rejoinAt = sys.millis() + REJOIN_MS end
  settingChanged()
  return true
end

local function toggled(on) beep(on and 900 or 600, 60) end

-- The radio off or on. True if that worked.
function switchRadio(on)
  local ok, err = wifi.radio(on)
  if not ok then failed("radio", err); return false end
  info = { on = false, connected = false, drops = info.drops } -- readRadio() sees it come on
  rejoinAt = nil
  settingChanged()
  return true
end

local function toggleRadio()
  local on = not info.on
  if not switchRadio(on) then return end
  toggled(on)
  forget()
  say(on and "radio on: joining" or "radio off")
end

local function setLimit()
  s.limit = not s.limit
  toggled(not s.limit)
  if s.limit then say("the router may drop you now", C.red)
  elseif info.on and s.listen > LISTEN_SAFE then setRadio("listen", LISTEN_SAFE) end
end

-- tests ---------------------------------------------------------------------------

function scan()
  local ok, err = wifi.scan()
  if not ok then failed("scan", err); return end
  scanning = true
  say("looking on every channel")
  beep(1200)
end

local function startPing()
  if burst then return end
  if not info.connected then failed("ping", "not connected"); return end
  burst = {}
  say("pinging the router")
  beep(1200)
end

-- The first ping apart (after a quiet spell, power save may have the radio asleep), then
-- the rest: average, lowest, highest, and jitter, the average change from one to the next.
function sumUp(times)
  local r, n, sum, jumps, jn, last = { lost = 0, first = times[1] or nil }, 0, 0, 0, 0, nil
  for k, t in ipairs(times) do
    if not t then r.lost, last = r.lost + 1, nil
    elseif k > 1 then
      n, sum, r.min, r.max = n + 1, sum + t, math.min(r.min or t, t), math.max(r.max or t, t)
      if last then jumps, jn = jumps + math.abs(t - last), jn + 1 end
      last = t
    end
  end
  r.loss = r.lost * 100 // #times
  if n > 0 then r.avg = sum / n end
  if jn > 0 then r.jitter = jumps / jn end
  return r
end

-- One ping a frame, so that the screen keeps moving; then github.com.
local function pingStep()
  burst[#burst + 1] = wifi.ping(nil, 1000) or false
  drawAt = 0
  if #burst < PINGS then return end
  ping, burst = sumUp(burst), nil
  if ping.lost == PINGS then failed("ping", "no answers"); return end
  local err
  dnsMs, tcpMs = wifi.tcp("github.com")
  if not dnsMs then err, tcpMs = tcpMs, nil end
  if err then failed("github.com", err); return end
  say(string.format("%d%% lost, %.1f ms", ping.loss, ping.avg or ping.first))
  beep(1200, 40)
end

function kbps(bytes, ms) return bytes / 1024 / math.max(ms, 1) * 1000 end

-- readings ------------------------------------------------------------------------

function batteryAvg()
  if #mv == 0 then return nil end
  local sum = 0
  for _, v in ipairs(mv) do sum = sum + v end
  return sum / #mv
end

function drain() -- mV a minute since the last change, nil for the first one
  if #mvHist < 7 then return nil end
  return (mvHist[#mvHist] - mvHist[1]) / ((#mvHist - 1) * 10 / 60)
end

function sinceS() return (sys.millis() - changedAt) // 1000 end

local function read(now)
  local v = sys.battery_mv() or 0
  if v > 0 and v < 5000 then mv[mvAt] = v; mvAt = mvAt % 32 + 1 end
  if now >= histAt and #mv > 0 then
    histAt = now + 10000
    mvHist[#mvHist + 1] = batteryAvg()
    if #mvHist > 61 then table.remove(mvHist, 1) end
  end
  if now >= readAt then
    readAt = now + 1000
    temp = sys.temp()
    readRadio()
    if info.on then
      win.on = win.on + 1
      local r = info.connected and info.rssi
      if r then
        win.up, win.sum = win.up + 1, win.sum + r
        win.lo, win.hi = math.min(win.lo or r, r), math.max(win.hi or r, r)
      end
    end
  end
  if scanning then
    local list, err = wifi.scan_result()
    if list then
      nets, scanning = list, false
      say(#list .. " networks found")
    elseif err ~= "running" then
      scanning = false
      failed("scan", err)
    end
  end
end

-- files ---------------------------------------------------------------------------

-- True once the row is on the card.
function log(why, ...)
  logAt = sys.millis() + LOG_EVERY_MS
  local ok = require("log")(why, ...)
  package.loaded.log = nil
  if not ok then say("log: SD card error", C.red); return false end
  rows, win = rows + 1, { on = 0, up = 0, sum = 0 } -- the next row's window starts
  return true
end

-- drawing (Font0 is 6 x 8; 40 characters a line) -------------------------------------

function tag(x, y, str, bg)
  box(x, y - 1, #str * 6 + 1, 9, bg)
  text(x + 1, y, str, C.black)
  return x + #str * 6 + 1
end

function pair(x, y, label, value, color)
  x = text(x, y, label, C.lgrey)
  return text(x + 6, y, value, color or C.white) + 8
end

function rule(y) box(0, y, 240, 1, C.dim) end
function onOff(v) return v and "on" or "off" end

local function header()
  box(0, 0, 240, 10, C.navy)
  local str, color = msg:sub(1, 32), msgColor
  if str == "" then
    local volts = batteryAvg()
    str, color = volts and string.format("%.0f mV", volts) or "", C.green
    if s.limit then text(202 - 6 * #str, 1, "LIMIT", C.red) end -- lifted
  end
  local x = text(2, 1, "WI-FI", C.white)
  if #str < 28 then text(x + 6, 1, P.title, C.yellow) end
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
    footer("!DEL reset|" .. P.foot .. "|TAB page")
  end
end

local function show() paint(draw, screen.overdrawn()) end

-- The rows of the SET page, one a line (text takes less memory than tables):
-- shortcut keys|label|setting|note (page_set.lua has the notes that change)
ITEMS = [[
o|RADIO|radio|
1q|TX POWER|tx|how loud it is
2w|SAVE|ps|naps in between
3e|LISTEN|listen|for save max
4r|PROTOCOL|proto|what it speaks
5t|BANDWIDTH|bw|channel width
d|LOAD|load|64 KB, repeated
s|SCAN|scan|all channels
p|PING|ping|router, 20 x
g|SPEED|speed|get 256 KB
l|LIMIT|limit|listen to 10
k|SOUND|beeps|key beeps
]]
ITEM = "([^|\n]+)|([^|]+)|([^|]+)|([^\n]*)\n"
N_ITEMS = 12

function itemName(n)
  for _, _, name in ITEMS:gmatch(ITEM) do
    n = n - 1
    if n == 0 then return name end
  end
end

-- Downloads `bytes` of the test file into `speed`, or returns nil and what went wrong.
function download(bytes)
  local r, err = wifi.download(SPEED_URL, bytes)
  if r and r.status ~= 200 then r, err = nil, "http " .. r.status end
  if not r then return nil, err end
  speed = { kbps = kbps(r.bytes, r.body_ms), head_ms = r.head_ms }
  return r
end

local function speedTest()
  if not info.connected then failed("speed", "not connected"); return end
  say("downloading, please wait", C.yellow)
  show() -- it blocks, so say so first
  local r, err = download(SPEED_BYTES)
  if not r then failed("speed", err); return end
  say(string.format("%d KB in %.1f s", r.bytes // 1024, r.body_ms / 1000))
  beep(1200, 40)
end

local TESTS = { scan = scan, ping = startPing, speed = speedTest, radio = toggleRadio, limit = setLimit }

-- Changes a setting down (-1) or up (1), or runs a test. True if there may be more to come.
function change(name, d)
  drawAt = 0
  if TESTS[name] then TESTS[name]()
  elseif name == "beeps" then
    beeps = not beeps
    beep(900)
  elseif name == "load" then
    s.load, loadAt = not s.load, 0
    toggled(s.load)
    settingChanged()
  else
    local list, n = RADIO[name][1], s[name] + d
    if name == "listen" and n > LISTEN_SAFE and not s.limit then
      say("over 10 needs LIMIT off (l)", C.orange)
      buzz()
    elseif not list[n] then buzz()
    elseif setRadio(name, n) then
      blip(n, #list)
      return true
    end
  end
  return false
end

local function resetAll()
  if busy then P.leave() end
  wifi.default()
  if not wifi.info().on then wifi.radio(true) end
  forget()
  info = { on = false, connected = false, drops = info.drops }
  for k, v in pairs(D) do s[k] = v end
  beeps = true
  readRadio()
  settingChanged()
  say("reset: the radio restarts")
  beep(1200, 200)
end

-- keys ----------------------------------------------------------------------------

-- Arrow keys arrive as k.up.. with Fn, or as the plain ; . , / characters.
local ARROWS = { [";"] = "up", ["."] = "down", [","] = "left", ["/"] = "right" }
-- With Shift a key gives another character. The shortcuts go by the key.
local SHIFTED = { ["!"] = "1", ["@"] = "2", ["#"] = "3", ["$"] = "4", ["%"] = "5" }

-- Changes `name` now, and on while the key is held.
local function press(key, name, d)
  if change(name, d) and (name == "tx" or name == "listen") then held, heldAt = { key, name, d }, sys.millis() + 400 end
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

-- What the keys do while a test runs: true, and a buzz, but for Tab and Del, which end it.
function waits(k)
  if k.tab or k.backspace or k.delete then return false end
  say("the test is running", C.orange)
  buzz()
  return true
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
  if not wifi or not screen.overdrawn then
    screen.clear(C.black)
    screen.text(4, 60, "Wi-Fi Lab needs newer firmware", C.white, 1)
    return
  end
  collectgarbage("setpause", 120) -- clean up early: the firmware needs memory too
  for k, v in pairs(D) do s[k] = v end
  readRadio()
  settingChanged()
  openPage(1)
  logAt = sys.millis() + LOG_EVERY_MS
end

function on_key(k)
  if not P then return end
  keyCount = keyCount + 1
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
  if k.space or c == " " then startPing()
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
  read(now)
  if held and now >= heldAt then
    if keys.down(held[1]) and change(held[2], held[3]) then heldAt = now + 100 else held = nil end
  end
  if rejoinAt and now >= rejoinAt and not held then
    rejoinAt = nil
    local ok, err = wifi.reconnect()
    if ok then say("joining again") else failed("join", err) end
  end
  if P.tick then P.tick(now) end
  if burst then pingStep()
  elseif s.load and not busy and now >= loadAt and info.connected then
    local r, err = wifi.download(SPEED_URL, LOAD_BYTES)
    if r and r.status == 200 then loadN, loadBytes, loadMs = loadN + 1, loadBytes + r.bytes, loadMs + r.body_ms
    else say("load: " .. (err or "http " .. r.status), C.orange) end
    loadAt, drawAt = sys.millis() + 2000, 0
  end
  if now >= logAt and not busy then log("auto") end
  if msg ~= "" and now >= msgUntil then msg, drawAt = "", 0 end
  if now >= drawAt and not dark then
    drawAt = now + 1000
    show()
  end
end

function on_exit()
  if P and P.leave then P.leave() end
end
