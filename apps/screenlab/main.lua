-- Screen Lab
-- version: 0.2
-- category: hardware
-- Try backlight and panel settings and see what they do to the screen, the
-- RGB LED and the battery (issue #37, ADR 0032). The LED's power is switched
-- by the backlight pin, so this is how to find out whether some PWM setting
-- keeps the LED working below full backlight.
--
-- The screen may go dark or unreadable during a test, so every setting has
-- its own key and every key beeps:
--   Sliders: the number-row key goes up, the key below it goes down, in
--   screen order: 1..6 backlight, 7..9 panel, 0 and - the LED. Shift
--   for fine steps; hold to repeat. Toggles: one key each. Del resets
--   everything (also a hardware reset of the panel). Space cycles the
--   Settings, Readings and Test pages, Tab shows help, Enter writes a log row.
-- The Test page shows the setting of the last key pressed above a still
-- pattern (color bars, grey and R/G/B ramps) and a moving ball and bar, to see
-- what each setting does to colors and motion. It draws straight to the
-- screen (screen.direct, firmware 0.17), not through the 8-bit off-screen
-- buffer the other pages use: the pattern is drawn once and only the moving
-- things each frame. Older firmware draws it through the buffer.
-- All keys keep working while G0 has the screen off. Nothing is saved: the
-- app starts at the firmware's defaults, and Fn+` puts them back on exit.
--
-- Log rows (Enter, and every 60 s) go to log_b<boot>.csv in the app's data
-- folder: every setting plus battery, drain, temperature and what the
-- backlight and panel report back.
--
-- The LED's color is only sent when it changes, not every frame: resending
-- it would hide whether the LED keeps its color on a starved supply. After
-- G0 or a reset, press k twice to send it again.

-- colors and lists --------------------------------------------------------------

local C = {
  white = screen.WHITE, black = screen.BLACK,
  yellow = screen.rgb(255, 255, 0), cyan = screen.rgb(0, 255, 255), red = screen.rgb(255, 0, 0),
  grey = screen.rgb(128, 128, 128), lgrey = screen.rgb(170, 170, 170), orange = screen.rgb(255, 165, 0),
  green = screen.rgb(64, 224, 96), navy = screen.rgb(0, 0, 128), darkred = screen.rgb(72, 16, 16),
  pink = screen.rgb(255, 180, 180), dim = screen.rgb(60, 60, 60),
  bl = screen.rgb(40, 100, 240), pn = screen.rgb(0, 160, 140), ld = screen.rgb(140, 70, 240),
  pw = screen.rgb(150, 150, 150), lg = screen.rgb(210, 210, 210),
}

local LEDC_HZ = 80000000 -- freq x 2^bits can't go above this
local FREQS = { 100, 128, 200, 256, 400, 500, 1000, 2000, 4000, 5000, 8000, 10000, 16000, 20000,
  25000, 32000, 40000, 50000, 64000, 80000, 100000, 125000, 156250, 200000, 250000, 312500,
  400000, 500000, 625000, 800000, 1000000 }
local FADES = { 0, 50, 100, 200, 300, 500, 1000, 2000, 3000, 5000, 10000 }
-- SPI write clock: 80 MHz / n. The panel's spec ends near 62 MHz, so 80 needs
-- the limit break.
-- Each is asked a hair above 80/n so the divider (which rounds the clock
-- down) picks n; the clock really used comes back from lcd.spi_clock().
local SPI = { 10000000, 13333334, 16000000, 20000000, 26666667, 40000000, 80000000 }
local SPI_OVER_SPEC = 7
-- FRCTRL2 frame rate by RTNA 0..31 (datasheet table, at the power-on porch).
local RATE_HZ = { 119, 111, 105, 99, 94, 90, 86, 82, 78, 75, 72, 69, 67, 64, 62, 60, 58, 57, 55,
  53, 52, 50, 49, 48, 46, 45, 44, 43, 42, 41, 40, 39 }
local COLORS = { { "white", 255, 255, 255 }, { "red", 255, 0, 0 }, { "green", 0, 255, 0 },
  { "blue", 0, 0, 255 } }
local LED_SAFE = 64 -- LED brightness above this needs the limit break (as in apps/led)
local LOG_EVERY_MS = 60000
local HOLD_MS, REPEAT_MS = 400, 70

-- Shift + key gives another character; settings follow the key, not the
-- character.
local SHIFTED = { ["!"] = "1", ["@"] = "2", ["#"] = "3", ["$"] = "4", ["%"] = "5", ["^"] = "6",
  ["&"] = "7", ["*"] = "8", ["("] = "9", [")"] = "0", ["_"] = "-", ["+"] = "=", ["{"] = "[",
  ["}"] = "]", ["|"] = "\\", [":"] = ";", ['"'] = "'", ["<"] = ",", [">"] = ".", ["?"] = "/",
  ["~"] = "`" }

-- state -------------------------------------------------------------------------

-- The firmware's defaults. freq/bits/duty are M5GFX's backlight PWM.
local D = {
  own = false, -- false: the firmware still drives the backlight its own way
  mode = "pwm", freq = 256, bits = 9, duty = 512, floor = 16, hpoint = 0, fadeMs = 500,
  faded = false, spi = 6, spiHz = 40000000, rate = 15, porch = 12,
  sleep = false, disp = true, idle = false, inv = false, depth = 16, gamma = 1, partial = false,
  led = LED_SAFE, color = 1, ledOn = true, limit = false, sound = true,
}
local s = {}
local page, help = 1, false
local dirty, drawAt = true, 0
local held, heldMs = nil, 0
local lastKey = "3"            -- the Test page's first row: the last setting key pressed
local direct = false           -- screen.direct() is on (the Test page)
local testShown = false        -- the Test page's still pattern is on the screen
local topShown = nil           -- what the Test page's top rows show (topText())
local patternDirty = false     -- draw it again (after a toggle, Del, ...)

-- readings
local mvRing, mvAt = {}, 1     -- the last 32 good battery readings
local mvHist, histAt = {}, 0   -- one average every 10 s, the last 10 minutes
local info = nil               -- backlight.info()
local status = nil             -- lcd.status()
local refresh = nil            -- lcd.refresh_hz()
local drawMs = nil             -- how long screen.show() takes (a full frame)
local temp = nil
local readAt, statusAt, refreshAt, logAt = 0, 0, 0, 0
local rows = 0
local logName = "log_b" .. tostring(sys.boot or 0) .. ".csv"

local function copy(t)
  local r = {}
  for k, v in pairs(t) do r[k] = v end
  return r
end

-- sound -------------------------------------------------------------------------

local notes, noteAt = {}, 0

local function play(seq)
  if not s.sound then return end
  notes = {}
  for i, n in ipairs(seq) do notes[i] = n end
  noteAt = 0
end

local function blip(frac)
  frac = math.max(0, math.min(1, frac))
  play({ { 300 + math.floor(1500 * frac), 25 } })
end
local function buzz() play({ { 160, 60 }, { 0, 40 }, { 160, 60 } }) end
local function toggled(on) play(on and { { 600, 40 }, { 900, 60 } } or { { 900, 40 }, { 600, 60 } }) end

local function playNotes()
  if #notes == 0 then return end
  local now = sys.millis()
  if now < noteAt then return end
  local n = table.remove(notes, 1)
  if n[1] > 0 then sound.tone(n[1], n[2]) end
  noteAt = now + n[2] + 15
end

-- applying settings ---------------------------------------------------------------

local function full() return 1 << s.bits end
local function maxFreq() return LEDC_HZ >> s.bits end

-- The dimmest lit duty: the floor is out of 255, like M5GFX's offset.
local function floorDuty()
  if s.floor == 0 then return 1 end
  return math.max(1, (s.floor * full() + 127) // 255)
end

local function applyBL()
  if s.mode == "pwm" then
    local f = backlight.pwm(s.freq, s.bits, s.duty, s.hpoint)
    if not f then return false end
  else
    backlight.gpio(s.mode == "high")
  end
  s.own, s.faded = true, false
  return true
end

-- Change backlight settings with `fn`; put them back if the LEDC refuses.
local function tryBL(fn)
  local before = copy(s)
  fn()
  if s.mode ~= "pwm" then return true end -- kept for when PWM is back (a)
  if applyBL() then return true end
  s = before
  return false
end

local function applyLed()
  led.brightness(s.led)
  local c = COLORS[s.color]
  if s.ledOn then led.set(c[2], c[3], c[4]) else led.set(0, 0, 0) end
end

-- Del: everything back to the defaults, sound on, panel hardware-reset.
local function resetAll()
  backlight.default()
  lcd.reset()
  s = copy(D)
  applyLed()
  play({ { 1200, 80 }, { 900, 80 }, { 600, 120 } })
end

-- sliders: step(dir, fine) -> true if it changed, frac() -> 0..1 -------------------

local function nextIn(list, v, dir)
  if dir > 0 then
    for _, x in ipairs(list) do if x > v then return x end end
  else
    for i = #list, 1, -1 do if list[i] < v then return list[i] end end
  end
  return nil
end

local function logFrac(v, lo, hi)
  if hi <= lo then return 0 end
  return math.log(math.max(v, lo) / lo) / math.log(hi / lo)
end

local SL = {}

SL.freq = {
  step = function(dir, fine)
    local new
    if fine then new = s.freq + dir * math.max(1, s.freq // 100) else new = nextIn(FREQS, s.freq, dir) end
    if not new or new < 1 or new > maxFreq() then return false end
    return tryBL(function() s.freq = new end)
  end,
  frac = function() return logFrac(s.freq, 100, maxFreq()) end,
}

SL.bits = {
  step = function(dir)
    local new = s.bits + dir
    if new < 1 or new > 14 or s.freq > LEDC_HZ >> new then return false end
    return tryBL(function()
      if dir > 0 then s.duty, s.hpoint = s.duty << 1, s.hpoint << 1
      else s.duty, s.hpoint = (s.duty + 1) >> 1, s.hpoint >> 1 end
      s.bits = new
      s.duty = math.min(s.duty, full())
      s.hpoint = math.min(s.hpoint, full() - 1)
    end)
  end,
  frac = function() return s.bits / 14 end,
}

SL.duty = {
  step = function(dir, fine)
    local step = fine and 1 or math.max(1, full() // 32)
    local new
    if dir > 0 then
      if s.duty >= full() then return false end
      new = s.duty == 0 and floorDuty() or math.min(full(), s.duty + step)
    else
      if s.duty == 0 then return false end
      new = s.duty - step
      if new < floorDuty() then new = 0 end
    end
    return tryBL(function() s.duty = new end)
  end,
  frac = function() return s.duty / full() end,
}

SL.floor = {
  step = function(dir, fine)
    local new = s.floor + dir * (fine and 1 or 4)
    if new < 0 or new > 255 then
      if (dir < 0 and s.floor == 0) or (dir > 0 and s.floor == 255) then return false end
      new = math.max(0, math.min(255, new))
    end
    s.floor = new
    if s.duty > 0 and s.duty < floorDuty() then -- keep the duty above the floor
      return tryBL(function() s.duty = floorDuty() end)
    end
    return true
  end,
  frac = function() return s.floor / 255 end,
}

SL.hpoint = {
  step = function(dir, fine)
    local new = s.hpoint + dir * (fine and 1 or math.max(1, full() // 16))
    if new < 0 or new > full() - 1 then
      if (dir < 0 and s.hpoint == 0) or (dir > 0 and s.hpoint == full() - 1) then return false end
      new = math.max(0, math.min(full() - 1, new))
    end
    return tryBL(function() s.hpoint = new end)
  end,
  frac = function() return s.hpoint / full() end,
}

SL.fade = {
  step = function(dir, fine)
    local new
    if fine then new = s.fadeMs + dir * 10 else new = nextIn(FADES, s.fadeMs, dir) end
    if not new or new < 0 or new > 10000 then return false end
    s.fadeMs = new
    return true
  end,
  frac = function() return logFrac(s.fadeMs + 10, 10, 10010) end,
}

SL.spi = {
  step = function(dir)
    local new = s.spi + dir
    if new < 1 or new > #SPI or (new == SPI_OVER_SPEC and not s.limit) then return false end
    s.spi = new
    s.spiHz = lcd.spi_clock(SPI[new])
    return true
  end,
  frac = function() return (s.spi - 1) / (#SPI - 1) end,
}

SL.rate = {
  step = function(dir) -- up = faster = a smaller RTNA
    local new = s.rate - dir
    if new < 0 or new > 31 then return false end
    s.rate = new
    lcd.frame_rate(new)
    return true
  end,
  frac = function() return (31 - s.rate) / 31 end,
}

SL.porch = {
  step = function(dir, fine)
    local new = s.porch + dir * (fine and 1 or 4)
    if (dir < 0 and s.porch == 1) or (dir > 0 and s.porch == 127) then return false end
    s.porch = math.max(1, math.min(127, new))
    lcd.porch(s.porch, s.porch)
    return true
  end,
  frac = function() return s.porch / 127 end,
}

SL.led = {
  step = function(dir, fine)
    local cap = s.limit and 255 or LED_SAFE
    local new = s.led + dir * (fine and 1 or 8)
    if (dir < 0 and s.led == 0) or (dir > 0 and s.led >= cap) then return false end
    s.led = math.max(0, math.min(cap, new))
    applyLed()
    return true
  end,
  frac = function() return s.led / 255 end,
}

SL.color = {
  step = function(dir)
    s.color = (s.color - 1 + dir) % #COLORS + 1
    applyLed()
    return true
  end,
  frac = function() return (s.color - 1) / (#COLORS - 1) end,
}

local SLIDER_KEYS = {
  ["1"] = { SL.freq, 1 }, q = { SL.freq, -1 },
  ["2"] = { SL.bits, 1 }, w = { SL.bits, -1 },
  ["3"] = { SL.duty, 1 }, e = { SL.duty, -1 },
  ["4"] = { SL.floor, 1 }, r = { SL.floor, -1 },
  ["5"] = { SL.hpoint, 1 }, t = { SL.hpoint, -1 },
  ["6"] = { SL.fade, 1 }, y = { SL.fade, -1 },
  ["7"] = { SL.spi, 1 }, u = { SL.spi, -1 },
  ["8"] = { SL.rate, 1 }, i = { SL.rate, -1 },
  ["9"] = { SL.porch, 1 }, o = { SL.porch, -1 },
  ["0"] = { SL.led, 1 }, p = { SL.led, -1 },
  ["-"] = { SL.color, 1 }, ["["] = { SL.color, -1 },
}

local function doSlider(a, fine)
  if a[1].step(a[2], fine) then blip(a[1].frac()) else buzz() end
  dirty = true
end

-- toggles -----------------------------------------------------------------------

local MODES = { pwm = "high", high = "low", low = "pwm" }

local TOGGLES = {
  a = function()
    local old = s.mode
    s.mode = MODES[s.mode]
    if not applyBL() then s.mode = old; buzz() return end
    toggled(s.mode ~= "low")
  end,
  s = function() -- hardware fade down to the floor, and back up
    if s.mode ~= "pwm" then buzz() return end
    if not s.own and not applyBL() then buzz() return end
    local target = s.faded and s.duty or floorDuty()
    if not backlight.fade(target, s.fadeMs) then buzz() return end
    s.faded = not s.faded
    toggled(not s.faded)
  end,
  d = function() s.sleep = not s.sleep; lcd.sleep(s.sleep); toggled(s.sleep) end,
  f = function() s.disp = not s.disp; lcd.display(s.disp); toggled(s.disp) end,
  g = function() s.idle = not s.idle; lcd.idle(s.idle); toggled(s.idle) end,
  h = function() s.inv = not s.inv; lcd.invert(s.inv); toggled(s.inv) end,
  j = function() s.depth = s.depth == 16 and 18 or 16; lcd.color_depth(s.depth); toggled(s.depth == 18) end,
  z = function() s.gamma = s.gamma % 4 + 1; lcd.gamma(s.gamma); blip((s.gamma - 1) / 3) end,
  x = function() s.partial = not s.partial; lcd.partial(s.partial); toggled(s.partial) end,
  k = function() s.ledOn = not s.ledOn; applyLed(); toggled(s.ledOn) end,
  l = function()
    s.limit = not s.limit
    if s.limit then
      play({ { 1000, 60 }, { 700, 60 }, { 1000, 60 }, { 700, 60 } })
      return
    end
    if s.spi == SPI_OVER_SPEC then s.spi = SPI_OVER_SPEC - 1; s.spiHz = lcd.spi_clock(SPI[s.spi]) end
    if s.led > LED_SAFE then s.led = LED_SAFE; applyLed() end
    toggled(false)
  end,
  m = function()
    if s.sound then s.sound = false else s.sound = true; toggled(true) end
  end,
}

-- readings and the log ----------------------------------------------------------

local function batteryAvg()
  if #mvRing == 0 then return nil end
  local sum = 0
  for _, v in ipairs(mvRing) do sum = sum + v end
  return sum / #mvRing
end

local function drain() -- mV per minute over the history, nil for the first minute
  if #mvHist < 7 then return nil end
  return (mvHist[#mvHist] - mvHist[1]) / ((#mvHist - 1) * 10 / 60)
end

local function bit(v, n) return (v >> n) & 1 == 1 end

-- RDDST against the settings: true when they match, nil when no answer.
local function statusMatches()
  if not status or status == 0 or status == -1 then return nil end
  return bit(status, 17) == not s.sleep and bit(status, 10) == s.disp and bit(status, 19) == s.idle
    and bit(status, 18) == s.partial and bit(status, 13) == not s.inv -- the board inverts by default
    and (status >> 20) & 7 == (s.depth == 18 and 6 or 5) and (status >> 6) & 7 == s.gamma - 1
end

local function blMode() return s.own and s.mode or "default" end

local function writeRow(why)
  if not storage.exists(logName) then
    storage.write(logName, "boot,uptime_ms,utc,why,bat_mv,drain_mv_min,temp_c,bl_mode,freq_set,"
      .. "freq_real,bits,duty,duty_real,floor,hpoint,fade_ms,faded,spi_hz,rate_rtna,porch,sleep,"
      .. "display,idle,invert,depth,gamma,partial,lcd_status,refresh_hz,draw_ms,led_level,"
      .. "led_color,led_on,limit\n")
  end
  refresh = lcd.refresh_hz()
  status = lcd.status()
  info = backlight.info()
  local mv, dr = batteryAvg(), drain()
  local function f1(v) return v and string.format("%.1f", v) or "" end
  local function b(v) return v and 1 or 0 end
  local fields = {
    sys.boot or 0, sys.millis(), sys.utc and sys.utc() or "", why,
    mv and math.floor(mv + 0.5) or "", dr and string.format("%.2f", dr) or "", f1(temp),
    blMode(), s.freq, info.freq, s.bits, s.duty, info.duty, s.floor, s.hpoint, s.fadeMs, b(s.faded),
    s.spiHz, s.rate, s.porch, b(s.sleep), b(s.disp), b(s.idle), b(s.inv), s.depth, s.gamma,
    b(s.partial), status and string.format("%08X", status) or "", refresh and string.format("%.1f", refresh) or "",
    f1(drawMs), s.led, COLORS[s.color][1], b(s.ledOn), b(s.limit),
  }
  for i, v in ipairs(fields) do fields[i] = tostring(v) end
  storage.append(logName, table.concat(fields, ",") .. "\n")
  rows = rows + 1
  logAt = sys.millis() + LOG_EVERY_MS
end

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
    readAt = now + 500
    info = backlight.info()
    temp = sys.temp and sys.temp() or nil
    dirty = true
  end
  if now >= statusAt then
    statusAt = now + 1000
    status = lcd.status()
  end
  if page == 2 and not help and now >= refreshAt then
    refreshAt = now + 3000
    refresh = lcd.refresh_hz()
  end
end

-- drawing (pixel positions match the mockup; Font0 is 6 x 8) ---------------------

local function text(x, y, str, color)
  screen.text(x, y, str, color, 1)
  return x + #str * 6
end

local function tag(x, y, str, bg)
  screen.rect(x, y - 1, #str * 6 + 1, 8, bg, true)
  text(x + 1, y, str, C.black)
  return x + #str * 6 + 1
end

local function fmtHz(f)
  if f < 1000 then return string.format("%dHz", f) end
  if f < 10000 then return string.format("%.2fkHz", f / 1000) end
  if f < 100000 then return string.format("%.1fkHz", f / 1000) end
  if f < 1000000 then return string.format("%dkHz", f // 1000) end
  return string.format("%.2fMHz", f / 1000000)
end

local function shortHz(f)
  if f >= 1000000 then return string.format("%.1fM", f / 1000000) end
  if f >= 1000 then return string.format("%.1fk", f / 1000) end
  return tostring(f)
end

local function fmtMhz(hz)
  if hz % 1000000 == 0 then return string.format("%dMHz", hz // 1000000) end
  return string.format("%.1fMHz", hz / 1000000)
end

local function header(title)
  screen.rect(0, 0, 240, 10, C.navy, true)
  text(2, 1, title, C.white)
  local mv = batteryAvg()
  local right = mv and string.format("%dmV", math.floor(mv + 0.5)) or "--mV"
  local lim = s.limit and " LIM ON " or " LIM off"
  local x = 240 - 2 - 6 * (#right + #lim)
  x = text(x, 1, right, C.white)
  text(x, 1, lim, s.limit and C.red or C.lgrey)
end

local function footer()
  screen.rect(0, 125, 240, 10, C.darkred, true)
  local x = tag(2, 127, "DEL", C.red)
  x = text(x + 3, 127, "reset", C.white)
  for _, kv in ipairs({ { "SPC", "page" }, { "TAB", "help" }, { "ENT", "mark" } }) do
    x = tag(x + 8, 127, kv[1], C.yellow)
    x = text(x + 3, 127, kv[2], C.white)
  end
end

local function sliderRow(y, stripe, key, label, value, frac, changed, note)
  local col = changed and C.orange or C.white
  screen.rect(0, y - 1, 2, 8, stripe, true)
  text(4, y, key, C.yellow)
  text(26, y, label, C.lgrey)
  text(60, y, value, col)
  screen.rect(118, y + 2, 50, 4, C.dim, true)
  local w = math.floor(math.max(0, math.min(1, frac)) * 50)
  if w > 0 then screen.rect(118, y + 2, w, 4, col, true) end
  text(176, y, note, C.grey)
end

-- items: { key, label, value, changed, keyColor }
local function toggleRow(y, items)
  local x = 5
  for _, it in ipairs(items) do
    x = text(x, y, it[1], it[5] or C.yellow)
    x = text(x + 3, y, it[2], C.lgrey)
    x = text(x + (#it[2] > 0 and 6 or 0), y, it[3], it[4] and C.orange or C.white) + 8
  end
end

local function onOff(v) return v and "on" or "off" end

-- The nine slider rows of the Settings page, top to bottom.
local function sliderRows()
  local f = full()
  local pct = s.duty * 100 / f
  local spiNote = s.spi == SPI_OVER_SPEC and "over spec" or (s.limit and "80 ok (L)" or "80 needs L")
  return {
    { C.bl, "1/q", "Freq", fmtHz(s.freq), SL.freq.frac(), s.freq ~= D.freq, "max " .. shortHz(maxFreq()) },
    { C.bl, "2/w", "Bits", tostring(s.bits), SL.bits.frac(), s.bits ~= D.bits, "1..14" },
    { C.bl, "3/e", "Duty", s.duty .. "/" .. f, SL.duty.frac(), s.duty * (1 << D.bits) ~= D.duty * f,
      string.format("%.1f%%", pct) },
    { C.bl, "4/r", "Floor", tostring(s.floor), SL.floor.frac(), s.floor ~= D.floor,
      string.format("min %.1f%%", floorDuty() * 100 / f) },
    { C.bl, "5/t", "Phase", tostring(s.hpoint), SL.hpoint.frac(), s.hpoint ~= D.hpoint, "hpoint" },
    { C.bl, "6/y", "Fade", s.fadeMs .. "ms", SL.fade.frac(), s.fadeMs ~= D.fadeMs, "for s" },
    { C.pn, "7/u", "SPI", fmtMhz(s.spiHz), SL.spi.frac(), s.spi ~= D.spi, spiNote },
    { C.pn, "8/i", "Rate", RATE_HZ[s.rate + 1] .. "Hz", SL.rate.frac(), s.rate ~= D.rate, "rtna " .. s.rate },
    { C.pn, "9/o", "Porch", s.porch .. "/" .. s.porch, SL.porch.frac(), s.porch ~= D.porch, "back/front" },
  }
end

local function ledRow(y)
  screen.rect(0, y - 1, 2, 8, C.ld, true)
  text(4, y, "0/p", C.yellow)
  text(26, y, "LED", C.lgrey)
  text(60, y, tostring(s.led), s.led ~= D.led and C.orange or C.white)
  text(84, y, "-/[", C.yellow)
  local c = COLORS[s.color]
  text(108, y, c[1], s.color ~= D.color and C.orange or C.white)
  screen.rect(142, y, 9, 7, screen.rgb(c[2], c[3], c[4]), true)
  text(176, y, s.limit and "L: to 255" or "L for >64", C.grey)
end

-- Each toggle's item for toggleRow(), by key.
local function toggleItems()
  local fadeState = (info and info.fading) and "run" or (s.faded and "down" or "idle")
  return {
    a = { "a", "", string.upper(s.mode), s.mode ~= "pwm" },
    s = { "s", "fade", fadeState, s.faded },
    k = { "k", "LED", onOff(s.ledOn), not s.ledOn },
    l = { "l", "LIM", s.limit and "ON" or "off", s.limit, C.pink },
    d = { "d", "Sleep", onOff(s.sleep), s.sleep },
    f = { "f", "Disp", onOff(s.disp), not s.disp },
    g = { "g", "Idle", onOff(s.idle), s.idle },
    h = { "h", "Inv", onOff(s.inv), s.inv },
    j = { "j", "", s.depth .. "bit", s.depth ~= 16 },
    z = { "z", "Gam", tostring(s.gamma), s.gamma ~= 1 },
    x = { "x", "Part", onOff(s.partial), s.partial },
    m = { "m", "Sound", onOff(s.sound), not s.sound },
  }
end

local function drawSettings()
  header("1/3 SETTINGS")
  local y = 12
  for _, r in ipairs(sliderRows()) do
    sliderRow(y, r[1], r[2], r[3], r[4], r[5], r[6], r[7])
    y = y + 8
  end
  ledRow(y)
  y = y + 11
  local t = toggleItems()
  toggleRow(y, { t.a, t.s, t.k, t.l })
  y = y + 9
  toggleRow(y, { t.d, t.f, t.g })
  y = y + 9
  toggleRow(y, { t.h, t.j, t.z, t.x })
  footer()
end

local function drawReadings()
  header("2/3 READINGS")
  local mv, dr = batteryAvg(), drain()
  local match = statusMatches()
  local panelNote, panelCol
  if match == nil then panelNote, panelCol = "no answer", C.grey
  elseif match then panelNote, panelCol = "= set", C.green
  else panelNote, panelCol = "differs", C.red end
  local panelLine, formatLine = "--", "--"
  if status and status ~= 0 and status ~= -1 then
    local mode = bit(status, 18) and "partial" or (bit(status, 19) and "idle" or "normal")
    panelLine = (bit(status, 17) and "awake" or "asleep") .. " " .. (bit(status, 10) and "on" or "off") .. " " .. mode
    local px = (status >> 20) & 7
    formatLine = (px == 6 and "18bit" or (px == 5 and "16bit" or "px" .. px)) ..
      (bit(status, 13) and "" or " inv") .. " gam" .. ((status >> 6) & 7) + 1
  end
  local blFreq, blDuty, blNote, dutyNote = "--", "--", "", ""
  if info then
    if info.mode == "high" or info.mode == "low" then
      blFreq, blDuty = "steady " .. info.mode, info.mode == "high" and "always on" or "off"
    else
      blFreq = info.freq .. " Hz"
      local f = 1 << info.bits
      blDuty = string.format("%d/%d %d%%", info.duty, f, info.duty * 100 // f)
      if info.mode == "pwm" and info.freq ~= s.freq then blNote = "asked " .. s.freq end
      dutyNote = info.mode == "default" and "firmware" or ""
    end
  end
  local groups = {
    { C.pw, {
      { "Battery", mv and string.format("%d mV", math.floor(mv + 0.5)) or "--", "avg of " .. #mvRing },
      { "Drain", dr and string.format("%.1f mV/min", dr) or "--", dr and "last 10 min" or "after 1 min" },
      { "Chip", temp and string.format("%.1f", temp) .. string.char(0xF8) .. "C" or "--", "ESP32 temp" },
    } },
    { C.bl, {
      { "BL freq", blFreq, blNote },
      { "BL duty", blDuty, dutyNote },
      { "BL fade", (info and info.fading) and "running" or (s.faded and "down" or "idle"), "" },
    } },
    { C.pn, {
      { "Panel", panelLine, panelNote, panelCol },
      { "Format", formatLine, panelNote, panelCol },
      { "Refresh", refresh and string.format("%.1f Hz", refresh) or "--", "scanline" },
      { "Draw", drawMs and string.format("%.1f ms/frame", drawMs) or "--", "at " .. fmtMhz(s.spiHz) },
    } },
    { C.lg, {
      { "Log", rows .. " rows", string.format("next %d:%02d", math.max(0, logAt - sys.millis()) // 60000,
        math.max(0, logAt - sys.millis()) // 1000 % 60) },
      { "File", logName, "boot " .. tostring(sys.boot or 0) },
    } },
  }
  local y = 12
  for _, g in ipairs(groups) do
    for _, r in ipairs(g[2]) do
      screen.rect(0, y - 1, 2, 9, g[1], true)
      text(5, y, r[1], C.lgrey)
      text(56, y, r[2], C.white)
      text(152, y, r[3], r[4] or C.grey)
      y = y + 9
    end
    y = y + 1
  end
  footer()
end

local function drawHelp()
  screen.rect(0, 0, 240, 10, C.navy, true)
  text(2, 1, "HELP", C.white)
  text(240 - 2 - 6 * 9, 1, "Tab: back", C.lgrey)
  local y = 12
  text(2, y, "SLIDERS top=up  below=down", C.cyan)
  text(164, y, "Shift=fine", C.grey)
  y = y + 9
  local pairs_ = { { "1q", "freq", "7u", "SPI  80:L" }, { "2w", "bits", "8i", "frame rate" },
    { "3e", "duty", "9o", "porch" }, { "4r", "floor", "0p", "LED  >64:L" },
    { "5t", "phase", "-[", "LED color" }, { "6y", "fade time", "", "" } }
  for _, p in ipairs(pairs_) do
    text(2, y, p[1], C.yellow); text(20, y, p[2], C.white)
    if p[3] ~= "" then text(122, y, p[3], C.yellow); text(140, y, p[4], C.white) end
    y = y + 8
  end
  y = y + 2
  text(2, y, "TOGGLES", C.cyan)
  y = y + 9
  local grid = { { { "a", "PWM/HI/LO" }, { "g", "idle" }, { "z", "gamma 1-4" } },
    { { "s", "fade dn/up" }, { "h", "invert" }, { "x", "partial" } },
    { { "d", "sleep" }, { "j", "16/18 bit" }, { "l", "LIMIT" } },
    { { "f", "display" }, { "k", "LED" }, { "m", "sound" } } }
  for _, line in ipairs(grid) do
    for i, kt in ipairs(line) do
      local x = 2 + (i - 1) * 80
      text(x, y, kt[1], kt[1] == "l" and C.pink or C.yellow)
      text(x + 9, y, kt[2], C.white)
    end
    y = y + 8
  end
  y = y + 3
  local x = text(2, y, "DEL", C.red)
  text(x + 6, y, "reset all + panel reset", C.white)
  y = y + 9
  x = text(2, y, "ENT", C.yellow)
  x = text(x + 6, y, "mark, auto 60s", C.white)
  x = text(x + 12, y, "SPC", C.yellow)
  text(x + 6, y, "page", C.white)
end

-- The Test page (layout as in the mockup) ---------------------------------------
-- Rows: header 0-9, last setting 12, color bars 21-60, grey ramp 62-69, R/G/B
-- ramps 71-94, motion lane 96-123, footer 125.

local BARS = { { 255, 255, 255 }, { 255, 255, 0 }, { 0, 255, 255 }, { 0, 255, 0 }, { 255, 0, 255 },
  { 255, 0, 0 }, { 0, 0, 255 }, { 0, 0, 0 } }
local LANE_Y, LANE_H = 96, 28
local LANE_W = 206          -- the ball and bar stay left of the checkerboard (x 208-239)
local LANE_BG = screen.rgb(8, 8, 16)
local BALL_R, BAR_W = 8, 3

-- The ball bounces, the bar sweeps left to right; speeds in pixels a second.
local mo = { bx = 70, by = 110, vx = 110, vy = 37, sx = 150, vs = 150,
  ox = nil, oy = nil, osx = nil, frames = 0, fpsAt = 0, fps = nil }

-- Which row of the Settings page each slider key belongs to ("led": the LED row).
local KEY_ROW = { ["1"] = 1, q = 1, ["2"] = 2, w = 2, ["3"] = 3, e = 3, ["4"] = 4, r = 4,
  ["5"] = 5, t = 5, ["6"] = 6, y = 6, ["7"] = 7, u = 7, ["8"] = 8, i = 8, ["9"] = 9, o = 9,
  ["0"] = "led", p = "led", ["-"] = "led", ["["] = "led" }

local function lastRow(y)
  local row = KEY_ROW[lastKey]
  if row == "led" then
    ledRow(y)
  elseif row then
    local r = sliderRows()[row]
    sliderRow(y, r[1], r[2], r[3], r[4], r[5], r[6], r[7])
  else
    local it = toggleItems()[lastKey]
    if it then toggleRow(y, { it }) end
  end
end

local function drawPattern()
  for i, c in ipairs(BARS) do screen.rect((i - 1) * 30, 21, 30, 40, screen.rgb(c[1], c[2], c[3]), true) end
  for i = 0, 15 do
    local v = i * 255 // 15
    screen.rect(i * 15, 62, 15, 8, screen.rgb(v, v, v), true)
  end
  for x = 0, 239 do -- one step per column: the panel's own color steps show as bands
    local v = x * 255 // 239
    screen.line(x, 71, x, 78, screen.rgb(v, 0, 0))
    screen.line(x, 79, x, 86, screen.rgb(0, v, 0))
    screen.line(x, 87, x, 94, screen.rgb(0, 0, v))
  end
  screen.rect(0, LANE_Y, 240, LANE_H, LANE_BG, true)
  for y = LANE_Y, LANE_Y + LANE_H - 1 do -- 1 px checkerboard: flicker and crosstalk
    for x = 208 + (y % 2), 239, 2 do screen.pixel(x, y, C.white) end
  end
  mo.ox, mo.osx = nil, nil
end

-- The top two rows, drawn over what was there (no buffer to clear).
local function drawTestTop()
  header("3/3 TEST " .. (mo.fps and string.format("%dfps", mo.fps) or ""))
  screen.rect(0, 10, 240, 10, C.black, true)
  lastRow(12)
end

-- What the top two rows show, to redraw them only when it changes: drawn
-- straight to the screen, each redraw is a blink.
local function topText()
  local mv = batteryAvg()
  local parts = { tostring(mo.fps), mv and math.floor(mv + 0.5) or "-", tostring(s.limit), lastKey }
  local row = KEY_ROW[lastKey]
  if row == "led" then
    parts[#parts + 1] = s.led .. "/" .. s.color
  elseif row then
    local r = sliderRows()[row]
    parts[#parts + 1] = r[4] .. "/" .. r[7] .. "/" .. tostring(r[6])
  else
    local it = toggleItems()[lastKey]
    if it then parts[#parts + 1] = it[3] end
  end
  return table.concat(parts, "|")
end

local function bounce(p, v, lo, hi)
  if p < lo then return lo + (lo - p), -v end
  if p > hi then return hi - (p - hi), -v end
  return p, v
end

-- Once a frame on the Test page: move the ball and bar, and count frames.
local function moveLane(now, dt)
  local t = math.min(dt, 100) / 1000
  mo.bx, mo.vx = bounce(mo.bx + mo.vx * t, mo.vx, BALL_R, LANE_W - 1 - BALL_R)
  mo.by, mo.vy = bounce(mo.by + mo.vy * t, mo.vy, LANE_Y + BALL_R, LANE_Y + LANE_H - 1 - BALL_R)
  mo.sx = (mo.sx + mo.vs * t) % (LANE_W - BAR_W)
  local bx, by, sx = math.floor(mo.bx + 0.5), math.floor(mo.by + 0.5), math.floor(mo.sx)
  -- Rub both out, then draw both, so neither leaves a hole in the other.
  if mo.ox then screen.circle(mo.ox, mo.oy, BALL_R, LANE_BG, true) end
  if mo.osx then screen.rect(mo.osx, LANE_Y, BAR_W, LANE_H, LANE_BG, true) end
  screen.rect(sx, LANE_Y, BAR_W, LANE_H, C.white, true)
  screen.circle(bx, by, BALL_R, C.orange, true)
  mo.ox, mo.oy, mo.osx = bx, by, sx
  mo.frames = mo.frames + 1
  if now >= mo.fpsAt + 1000 then
    if mo.fpsAt > 0 then mo.fps = math.floor(mo.frames * 1000 / (now - mo.fpsAt) + 0.5) end
    mo.frames, mo.fpsAt = 0, now
    dirty = true
  end
end

local function testPage() return page == 3 and not help end

-- The Test page draws straight to the screen (screen.direct) and keeps the
-- buffer the other pages use. Freeing the buffer instead (0.2) fragmented the
-- heap so it could not be had back, and the other pages then flickered.
local function setDirect(on)
  if on ~= direct then screen.direct(on); direct = on end
end

-- Settings, Readings or help: the whole page through the buffer.
local function drawPage()
  if screen.direct then setDirect(false) end
  testShown = false
  mo.fps, mo.fpsAt = nil, 0
  screen.clear(C.black)
  if help then drawHelp() elseif page == 1 then drawSettings() else drawReadings() end
  local t0 = sys.millis()
  screen.show()
  local dt = sys.millis() - t0
  drawMs = drawMs and drawMs * 0.9 + dt * 0.1 or dt
end

-- The Test page, once a frame. Straight to the screen: the pattern once, the
-- top rows when they change, the ball and bar each frame. On firmware without
-- screen.direct: the whole page through the 8-bit buffer each frame (no
-- flicker, but the ramps lose most of their steps).
local function drawTest(now, dt)
  if not screen.direct then
    screen.clear(C.black)
    drawPattern()
    footer()
    drawTestTop()
    moveLane(now, dt)
    screen.show()
    return
  end
  setDirect(true)
  if screen.overdrawn() then patternDirty = true end -- the low-battery warning was over it
  if not testShown or patternDirty then
    screen.clear(C.black)
    drawPattern()
    footer()
    testShown, patternDirty, topShown = true, false, nil
  end
  local top = topText()
  if top ~= topShown then
    drawTestTop()
    topShown = top
  end
  moveLane(now, dt)
end

-- lifecycle -----------------------------------------------------------------------

local OFF_KEYS = { "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "-", "q", "w", "e", "r", "t",
  "y", "u", "i", "o", "p", "[", "a", "s", "d", "f", "g", "h", "j", "k", "l", "z", "x", "m",
  "backspace", "enter", "space", "tab", "shift" }

function on_start()
  s = copy(D)
  screen.buffered(true)
  if not backlight or not lcd then
    screen.clear(C.black)
    text(4, 60, "Screen Lab needs firmware 0.16 or newer", C.white)
    screen.show()
    return
  end
  if screen.off_keys then screen.off_keys(OFF_KEYS) end
  applyLed() -- the first LED call puts the backlight at full (ADR 0023)
  local i = backlight.info()
  if i.mode == "default" and i.bits == D.bits then D.duty = i.duty end
  s.duty = D.duty
  logAt = sys.millis() + LOG_EVERY_MS
end

function on_key(k)
  if not backlight then return end
  local c = k.char
  if k.backspace or k.delete then
    help, held = false, nil
    resetAll()
  elseif k.tab then
    help = not help
  elseif k.enter then
    writeRow("mark")
    play({ { 880, 300 } })
  elseif k.space or c == " " then
    page = page % 3 + 1
  elseif c then
    local base = SHIFTED[c] or c:lower()
    help = false -- any key closes help, and still does its job
    local a = SLIDER_KEYS[base]
    if a then
      doSlider(a, k.shift)
      held, heldMs = base, 0
      lastKey = base
    elseif TOGGLES[base] then
      TOGGLES[base]()
      lastKey = base
    end
  end
  -- A slider only changes the Test page's first row. Anything else may have
  -- reset or reformatted the panel (Del, depth, sleep...), so the still
  -- pattern is drawn again.
  if not (c and SLIDER_KEYS[SHIFTED[c] or c:lower()]) then patternDirty = true end
  dirty = true
end

function on_frame(dt)
  if not backlight then return end
  local now = sys.millis()
  playNotes()
  if held then
    if keys.down(held) then
      heldMs = heldMs + dt
      if heldMs >= HOLD_MS then
        heldMs = heldMs - REPEAT_MS
        doSlider(SLIDER_KEYS[held], keys.down("shift"))
      end
    else
      held = nil
    end
  end
  sample(now)
  if now >= logAt then writeRow("auto") end
  if testPage() then
    drawTest(now, dt)
    dirty = false
  elseif dirty or now >= drawAt then
    drawPage()
    dirty, drawAt = false, now + 250
  end
end
