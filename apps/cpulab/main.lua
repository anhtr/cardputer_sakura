-- CPU Lab
-- version: 0.1
-- category: hardware
-- Change the CPU clock, sleep between frames and frame pacing by hand, and
-- see what each does to battery drain, temperature and speed (issue #51,
-- ADR 0033).
--
-- Arrow keys (with or without Fn): up/down pick a row, left/right change it
-- (or run it, on the three test rows). The letter keys below are shortcuts
-- that do the same and move the cursor to their row.
-- Keys (each one beeps; the beep's pitch is itself a test at low clocks):
--   1 / q  clock up / down: 240, 160, 80 MHz; 40, 20, 10 MHz need the
--          limit break (l), because the bus clock slows down with them
--   2 / w  light sleep in every frame: off, 1 .. 100 ms
--   3 / e  pace: how often the app does its work (draws), 33 ms .. 1 s
--   d      load: idle (redraw once a second) or draw (whole screen every
--          paced frame, with a block moving along the LOAD row)
--   l      limit break      m  key beeps on/off
--   b      benchmark: a Lua loop and one full screen push
--   x      SD card test: write, read back and check a 4 KB file
--   n      a 440 Hz tone, to hear whether the pitch holds
--   Del    reset everything     Enter  write a log row     Tab  help
-- The drain resets when a setting changes, so it reads "since the change".
-- Log rows (Enter, and every 60 s) go to log_b<boot>.csv in the app's data
-- folder. Nothing is saved: the app starts at 240 MHz, and leaving it (Fn+`)
-- puts 240 MHz back.

local C = {
  white = screen.WHITE, black = screen.BLACK, navy = screen.NAVY,
  yellow = screen.rgb(255, 255, 0), red = screen.rgb(255, 0, 0), orange = screen.rgb(255, 165, 0),
  grey = screen.rgb(128, 128, 128), lgrey = screen.rgb(170, 170, 170), green = screen.rgb(64, 224, 96),
  darkred = screen.rgb(72, 16, 16), dim = screen.rgb(73, 73, 85), cyan = screen.rgb(0, 255, 255), -- dim: grey in the 8-bit buffer
}

local CLOCKS = { 10, 20, 40, 80, 160, 240 }   -- MHz, low to high
local SAFE_CLOCK = 4                          -- 80 MHz: lower needs the limit break
local SLEEPS = { 0, 1, 2, 5, 10, 15, 20, 25, 30, 50, 100 } -- ms per frame, 0 = off
local PACES = { 33, 50, 66, 100, 200, 500, 1000 }          -- ms between the app's work
local BENCH_N = 50000                          -- Lua loop iterations
local SD_FILE = "sdtest.txt"                   -- always the same 4 KB, so the name is never reused
local LOG_EVERY_MS = 60000

local D = { clock = 6, sleep = 1, pace = 1, load = "idle", limit = false, sound = true }
local s = {}
local help = false
local cursor = 1             -- the row the arrow keys work on (ITEMS below)
local msg, msgColor, msgUntil = "", C.white, 0

-- readings
local mvRing, mvAt = {}, 1   -- the last 32 good battery readings
local mvHist, histAt = {}, 0 -- one average every 10 s, the last 10 minutes
local changedAt = 0          -- the last setting change (the drain starts again)
local temp, info = nil, nil
local busyUs = 0             -- the app's own time per frame, averaged
local winStart, winSlept, asleepPct = 0, 0, 0
local bench = nil            -- { lua_ms, push_ms, mhz }
local sd = nil               -- { ok, write_ms, read_ms }
local keyCount, lastKey = 0, "-"
local rows, logAt, readAt = 0, 0, 0
local logName = "log_b" .. tostring(sys.boot or 0) .. ".csv"
local acc, drawAt = 0, 0     -- pacing
local block, blockDir = 132, 1

local function copy(t)
  local r = {}
  for k, v in pairs(t) do r[k] = v end
  return r
end

-- sound ---------------------------------------------------------------------------

local function beep(freq, ms) if s.sound then sound.tone(freq, ms or 30) end end
local function blip(frac) beep(300 + math.floor(1500 * math.max(0, math.min(1, frac))), 25) end
local function buzz() beep(160, 120) end
local function toggled(on) beep(on and 900 or 600, 60) end

-- settings ------------------------------------------------------------------------

local function settingChanged()
  changedAt = sys.millis()
  -- The drain starts again with readings taken after the change only: the
  -- ring is emptied too, and the first point waits until it has filled again
  -- (32 readings take 1 s at 30 frames a second, about 4 s with 100 ms sleep).
  mvRing, mvAt = {}, 1
  mvHist, histAt = {}, changedAt + 5000
  winStart, winSlept = sys.micros(), 0
end

local function say(text, color)
  msg, msgColor, msgUntil = text, color or C.white, sys.millis() + 5000
end

local function applyClock()
  local mhz = CLOCKS[s.clock]
  local got, err = cpu.freq(mhz)
  if not got then
    say("clock " .. mhz .. ": " .. tostring(err), C.red)
    buzz()
    s.clock = D.clock
    for i, v in ipairs(CLOCKS) do if v == cpu.info().mhz then s.clock = i end end
    return false
  end
  say("clock now " .. got .. " MHz")
  return true
end

local function step(list, idx, dir)
  local n = idx + dir
  if n < 1 or n > #list then return nil end
  return n
end

local function changeClock(dir)
  local n = step(CLOCKS, s.clock, dir)
  if not n then buzz(); return end
  if n < SAFE_CLOCK and not s.limit then
    say("below 80 MHz needs LIMIT on", C.orange)
    buzz()
    return
  end
  s.clock = n
  if applyClock() then blip((n - 1) / (#CLOCKS - 1)) end
  settingChanged()
end

local function changeList(field, list, dir)
  local n = step(list, s[field], dir)
  if not n then buzz(); return end
  s[field] = n
  blip((n - 1) / (#list - 1))
  settingChanged()
end

local function resetAll()
  cpu.default()
  s = copy(D)
  help = false
  bench, sd = nil, nil
  say("reset to defaults")
  settingChanged()
  beep(500, 80)
end

-- tests ---------------------------------------------------------------------------

local drawScreen -- below

local function runBench()
  local t0 = sys.micros()
  local x = 0
  for i = 1, BENCH_N do x = x + i % 7 end
  local luaUs = sys.micros() - t0
  drawScreen(sys.millis())
  t0 = sys.micros()
  screen.show()
  local pushUs = sys.micros() - t0
  bench = { lua_ms = luaUs / 1000, push_ms = pushUs / 1000, mhz = cpu.info().mhz }
  say(string.format("bench: %d loops/ms", math.floor(BENCH_N / math.max(bench.lua_ms, 0.001))))
  beep(1200, 40)
end

local function sdPattern()
  local parts = {}
  for i = 0, 63 do parts[#parts + 1] = string.format("%02d", i % 100) .. string.rep(string.char(65 + i % 26), 61) .. "\n" end
  return table.concat(parts) -- 64 lines of 64 bytes
end

local function runSd()
  local data = sdPattern()
  local t0 = sys.micros()
  local okW = storage.write(SD_FILE, data)
  local t1 = sys.micros()
  local back = storage.read(SD_FILE)
  local t2 = sys.micros()
  local ok = okW and back == data
  sd = { ok = ok, write_ms = (t1 - t0) / 1000, read_ms = (t2 - t1) / 1000 }
  say(ok and "SD: 4 KB read back ok" or "SD: test failed", ok and C.green or C.red)
  if ok then beep(1200, 40) else buzz() end
end

-- readings and the log ------------------------------------------------------------

local function batteryAvg()
  if #mvRing == 0 then return nil end
  local sum = 0
  for _, v in ipairs(mvRing) do sum = sum + v end
  return sum / #mvRing
end

local function drain() -- mV per minute since the last change, nil for its first minute
  if #mvHist < 7 then return nil end
  return (mvHist[#mvHist] - mvHist[1]) / ((#mvHist - 1) * 10 / 60)
end

local function sinceS() return (sys.millis() - changedAt) // 1000 end

local function sample(now)
  local mv = sys.battery_mv and sys.battery_mv()
  if mv and mv > 0 and mv < 5000 then
    mvRing[mvAt] = mv
    mvAt = mvAt % 32 + 1
  end
  if now >= histAt then
    histAt = now + 10000
    local avg = batteryAvg()
    if avg then
      mvHist[#mvHist + 1] = avg
      if #mvHist > 61 then table.remove(mvHist, 1) end
    end
  end
  if now >= readAt then
    readAt = now + 1000
    temp = sys.temp and sys.temp() or nil
    info = cpu.info()
    local win = sys.micros() - winStart
    if win > 0 then asleepPct = math.min(100, winSlept * 100 // math.max(1, win // 1)) end
    winStart, winSlept = sys.micros(), 0
  end
end

local function writeRow(why)
  if not storage.exists(logName) then
    storage.write(logName, "boot,uptime_ms,utc,why,bat_mv,drain_mv_min,since_s,temp_c,cpu_mhz,"
      .. "cpu_real_mhz,apb_mhz,sleep_ms,asleep_pct,pace_ms,load,busy_ms,heap_free,heap_largest,"
      .. "lua_used,bench_mhz,bench_lua_ms,bench_push_ms,sd_ok,sd_write_ms,sd_read_ms,keys,limit\n")
  end
  local i = cpu.info()
  local mv, dr = batteryAvg(), drain()
  local free, largest = 0, 0
  if sys.heap then free, largest = sys.heap() end
  local used = sys.memory()
  local function f1(v) return v and string.format("%.1f", v) or "" end
  local function f2(v) return v and string.format("%.2f", v) or "" end
  local fields = {
    sys.boot or 0, sys.millis(), sys.utc and sys.utc() or "", why,
    mv and math.floor(mv + 0.5) or "", f2(dr), sinceS(), f1(temp),
    CLOCKS[s.clock], i.mhz, i.apb_hz // 1000000, SLEEPS[s.sleep], asleepPct, PACES[s.pace], s.load,
    f2(busyUs / 1000), free, largest, used,
    bench and bench.mhz or "", bench and f2(bench.lua_ms) or "", bench and f2(bench.push_ms) or "",
    sd and (sd.ok and 1 or 0) or "", sd and f2(sd.write_ms) or "", sd and f2(sd.read_ms) or "",
    keyCount, s.limit and 1 or 0,
  }
  for k, v in ipairs(fields) do fields[k] = tostring(v) end
  storage.append(logName, table.concat(fields, ",") .. "\n")
  rows = rows + 1
  logAt = sys.millis() + LOG_EVERY_MS
end

-- drawing (Font0 is 6 x 8; 40 characters a line) ----------------------------------

local function text(x, y, str, color)
  screen.text(x, y, str, color, 1)
  return x + #str * 6
end

local function tag(x, y, str, bg)
  screen.rect(x, y - 1, #str * 6 + 1, 8, bg, true)
  text(x + 1, y, str, C.black)
  return x + #str * 6 + 1
end

-- The battery on the right, or for 5 s the last message (31 characters fit).
local function header(now)
  screen.rect(0, 0, 240, 10, C.navy, true)
  text(2, 1, "CPU Lab", C.white)
  local right, color = msg, msgColor
  if now >= msgUntil then
    local mv = batteryAvg()
    right, color = mv and string.format("%dmV", math.floor(mv + 0.5)) or "--mV", C.white
  end
  text(240 - 2 - 6 * #right, 1, right, color)
end

local function footer()
  screen.rect(0, 125, 240, 10, C.darkred, true)
  local x = tag(2, 127, "DEL", C.red)
  x = text(x + 3, 127, "reset", C.white)
  -- Font0 has arrows at 0x18..0x1B: up, down, right, left.
  for _, kv in ipairs({ { "\24\25", "pick" }, { "\27\26", "set" }, { "ENT", "log" }, { "TAB", "help" } }) do
    x = tag(x + 5, 127, kv[1], C.yellow)
    x = text(x + 3, 127, kv[2], C.white)
  end
end

local function row(y, key, label, value, changed, note, sel)
  if sel then screen.rect(0, y - 1, 240, 9, C.dim, true) end
  text(2, y, key, C.yellow)
  text(26, y, label, sel and C.white or C.lgrey)
  local x = text(66, y, value, changed and C.orange or C.white)
  if note then text(math.max(x + 6, 132), y, note, sel and C.lgrey or C.grey) end
end

local function fmtK(b) return string.format("%dk", b // 1024) end

local function mmss(sec) return string.format("%d:%02d", sec // 60, sec % 60) end

-- One row per item, in the order the arrow keys walk them (ITEMS).
local ROW_Y = 12           -- first row; then every 10 px
local STATS_Y = 104        -- the two rows of readings, below a line

local function rowY(n) return ROW_Y + (n - 1) * 10 end

local function drawMain(now)
  local i = info or cpu.info()
  local mhz = CLOCKS[s.clock]
  local real = i.mhz ~= mhz and (" real " .. i.mhz) or ""
  row(rowY(1), "1/q", "CLOCK", mhz .. " MHz" .. real, s.clock ~= D.clock,
    "APB " .. (i.apb_hz // 1000000) .. " MHz", cursor == 1)
  local sl = SLEEPS[s.sleep]
  row(rowY(2), "2/w", "SLEEP", sl == 0 and "off" or (sl .. " ms"), s.sleep ~= D.sleep,
    "asleep " .. asleepPct .. "%", cursor == 2)
  row(rowY(3), "3/e", "PACE", PACES[s.pace] .. " ms", s.pace ~= D.pace,
    "busy " .. string.format("%.1f", busyUs / 1000) .. " ms", cursor == 3)
  row(rowY(4), "d", "LOAD", s.load, s.load ~= D.load, s.load == "idle" and "redraw 1/s" or nil, cursor == 4)
  if s.load == "draw" then -- something that moves, so the screen really changes each frame
    block = block + blockDir * 6
    if block > 226 or block < 132 then blockDir = -blockDir end
    screen.rect(block, rowY(4), 10, 7, C.green, true)
  end
  row(rowY(5), "l", "LIMIT", s.limit and "ON" or "off", s.limit, "allows 40-10 MHz", cursor == 5)
  row(rowY(6), "m", "SOUND", s.sound and "on" or "off", not s.sound, "key beeps", cursor == 6)
  if bench then
    row(rowY(7), "b", "BENCH", string.format("lua %.1f ms", bench.lua_ms), false,
      string.format("push %.1f ms @%d", bench.push_ms, bench.mhz), cursor == 7)
  else
    row(rowY(7), "b", "BENCH", "-", false, "loop + push", cursor == 7)
  end
  if sd then
    row(rowY(8), "x", "SD", sd.ok and "ok" or "FAILED", not sd.ok,
      string.format("w %.1f r %.1f ms", sd.write_ms, sd.read_ms), cursor == 8)
  else
    row(rowY(8), "x", "SD", "-", false, "write + read 4 KB", cursor == 8)
  end
  row(rowY(9), "n", "TONE", "440 Hz", false, "pitch holds?", cursor == 9)

  screen.rect(0, STATS_Y - 3, 240, 1, C.dim, true)
  local dr = drain()
  local x = text(2, STATS_Y, "DRAIN", C.lgrey)
  x = text(x + 6, STATS_Y, dr and string.format("%.2f mV/min", dr) or "wait 1 min", C.cyan)
  text(x + 6, STATS_Y, "over " .. mmss(sinceS()), C.grey)
  local t = temp and string.format("%.1fC", temp) or "-C"
  text(238 - 6 * #t, STATS_Y, t, C.white)
  local free, largest = 0, 0
  if sys.heap then free, largest = sys.heap() end
  local y = STATS_Y + 10
  x = text(2, y, "HEAP", C.lgrey)
  x = text(x + 6, y, fmtK(free) .. "/" .. fmtK(largest), C.white)
  x = text(x + 12, y, "LUA", C.lgrey)
  x = text(x + 6, y, fmtK(sys.memory()), C.white)
  x = text(x + 12, y, "KEYS", C.lgrey)
  text(x + 6, y, keyCount .. " " .. lastKey, C.white)
end

local HELP = {
  "\24\25 pick a row, \27\26 change or run it",
  "1/q clock  2/w sleep  3/e pace",
  "Below 80 MHz (LIMIT on) the bus clock",
  "slows too: screen SPI, backlight PWM.",
  "Sleep: light sleep in every frame;",
  "keys pressed then may be missed.",
  "Pace: how often the app draws.",
  "d load  l limit  m sound  b bench",
  "x SD check  n tone  Del reset",
  "Enter log row (also every 60 s).",
  "Drain restarts at each change:",
  "wait 1 min, 5+ for a good reading.",
  "Fn+Esc leaves and puts 240 MHz back.",
}

local function drawHelp()
  for k, line in ipairs(HELP) do text(4, 3 + (k - 1) * 10, line, k == 1 and C.yellow or C.white) end
end

drawScreen = function(now)
  screen.clear(C.black)
  if help then
    drawHelp()
  else
    header(now)
    drawMain(now)
    footer()
  end
end

-- lifecycle -----------------------------------------------------------------------

function on_start()
  s = copy(D)
  screen.buffered(true)
  if not cpu then
    screen.clear(C.black)
    text(4, 60, "CPU Lab needs firmware 0.18 or newer", C.white)
    screen.show()
    return
  end
  info = cpu.info()
  for k, v in ipairs(CLOCKS) do if v == info.mhz then s.clock = k end end
  settingChanged()
  logAt = sys.millis() + LOG_EVERY_MS
end

local function toggleLoad()
  s.load = s.load == "idle" and "draw" or "idle"
  toggled(s.load == "draw")
  settingChanged()
end

local function toggleLimit()
  s.limit = not s.limit
  toggled(s.limit)
  if not s.limit and s.clock < SAFE_CLOCK then
    s.clock = SAFE_CLOCK
    applyClock()
    settingChanged()
  end
end

local function toggleSound()
  s.sound = not s.sound
  sound.tone(s.sound and 900 or 600, 60) -- always heard, so muting is noticed
end

local function tone() sound.tone(440, 400) end

-- The rows the arrow keys move over, in screen order. `set(dir)` is what
-- left (-1) and right (+1) do; toggles and tests ignore the direction.
local ITEMS = {
  { key = "1", set = changeClock },
  { key = "2", set = function(dir) changeList("sleep", SLEEPS, dir) end },
  { key = "3", set = function(dir) changeList("pace", PACES, dir) end },
  { key = "d", set = toggleLoad },
  { key = "l", set = toggleLimit },
  { key = "m", set = toggleSound },
  { key = "b", set = runBench },
  { key = "x", set = runSd },
  { key = "n", set = tone },
}
local SHORTCUT_ROW = { ["1"] = 1, q = 1, ["2"] = 2, w = 2, ["3"] = 3, e = 3, d = 4, l = 5, m = 6,
  b = 7, x = 8, n = 9 }

local function moveCursor(dir)
  cursor = (cursor - 1 + dir) % #ITEMS + 1
  beep(700 + 60 * cursor, 15)
end

local ACTIONS = {
  ["1"] = function() changeClock(1) end,
  q = function() changeClock(-1) end,
  ["2"] = function() changeList("sleep", SLEEPS, 1) end,
  w = function() changeList("sleep", SLEEPS, -1) end,
  ["3"] = function() changeList("pace", PACES, 1) end,
  e = function() changeList("pace", PACES, -1) end,
  d = toggleLoad, l = toggleLimit, m = toggleSound,
  b = runBench, x = runSd, n = tone,
}

-- Arrow keys arrive as k.up.. with Fn, or as the plain ; . , / characters.
local ARROWS = { [";"] = "up", ["."] = "down", [","] = "left", ["/"] = "right" }

function on_key(k)
  if not cpu then return end
  keyCount = keyCount + 1
  local c = k.char
  lastKey = c or (k.enter and "ent" or k.tab and "tab" or (k.backspace or k.delete) and "del"
    or k.up and "\24" or k.down and "\25" or k.left and "\27" or k.right and "\26" or "?")
  if k.backspace or k.delete then
    resetAll()
  elseif k.tab then
    help = not help
  elseif k.enter then
    writeRow("mark")
    say("log row " .. rows .. " written")
    beep(880, 200)
  else
    local arrow = k.up and "up" or k.down and "down" or k.left and "left" or k.right and "right"
      or (c and ARROWS[c])
    help = false -- any key closes help, and still does its job
    if arrow == "up" then
      moveCursor(-1)
    elseif arrow == "down" then
      moveCursor(1)
    elseif arrow then
      ITEMS[cursor].set(arrow == "right" and 1 or -1)
    elseif c then
      local base = c:lower()
      local a = ACTIONS[base]
      if a then
        a()
        cursor = SHORTCUT_ROW[base] or cursor
      end
    end
  end
  drawAt = 0 -- show the change at once
end

function on_frame(dt)
  if not cpu then return end
  local t0 = sys.micros()
  local now = sys.millis()
  sample(now)
  if now >= logAt then writeRow("auto") end
  acc = acc + dt
  if acc >= PACES[s.pace] or drawAt == 0 then
    acc = 0
    -- The work: idle redraws once a second, draw redraws every paced frame.
    if s.load == "draw" or now >= drawAt then
      drawScreen(now)
      screen.show()
      drawAt = now + 1000
    end
  end
  local busy = sys.micros() - t0
  busyUs = busyUs + (busy - busyUs) / 8
  local sl = SLEEPS[s.sleep]
  if sl > 0 then
    local slept, err = cpu.light_sleep(sl)
    if slept then
      winSlept = winSlept + slept
    elseif err then
      say("sleep: " .. tostring(err), C.red)
      s.sleep = 1
      settingChanged()
    end
  end
end
