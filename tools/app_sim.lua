-- App simulator: runs a Cardputer Lua app on the build machine with fake
-- hardware, pressing random keys, to catch crashes before they ship.
--
--   build/lua_run tools/app_sim.lua apps/snake [frames]
--
-- Checks the same things the device enforces: argument types (including
-- "number has no integer representation" for screen coordinates), a memory
-- ceiling, and callbacks that never return. Exits non-zero on any error.
-- It cannot check how things look; that still needs the real screen.

local app_dir = assert(arg[1], "usage: app_sim.lua <app folder> [frames]")
local frames = tonumber(arg[2] or "") or 900
local MEMORY_LIMIT = 120 * 1024 -- a safe estimate of what the device gives one app
local CALL_LIMIT_S = 0.5        -- the device stops a callback after 3 s; be stricter here

math.randomseed(12345)

-- argument checks that mirror the C API (luaL_check*) -------------------------
local function fail(level, msg) error(msg, level + 1) end

local function int(v, name, fn, optional)
  if v == nil and optional then return end
  if type(v) ~= "number" then
    fail(3, ("bad argument '%s' to '%s' (number expected, got %s)"):format(name, fn, type(v)))
  end
  if math.tointeger(v) == nil then
    fail(3, ("bad argument '%s' to '%s' (number has no integer representation: %s)"):format(name, fn, v))
  end
end

local function str(v, name, fn, optional)
  if v == nil and optional then return end
  if type(v) ~= "string" and type(v) ~= "number" then
    fail(3, ("bad argument '%s' to '%s' (string expected, got %s)"):format(name, fn, type(v)))
  end
end

-- fake hardware -----------------------------------------------------------------
local W, H = 240, 135
local screen = {
  BLACK = 0x0000, WHITE = 0xFFFF, RED = 0xF800, GREEN = 0x07E0, BLUE = 0x001F,
  YELLOW = 0xFFE0, CYAN = 0x07FF, MAGENTA = 0xF81F, ORANGE = 0xFDA0,
  GREY = 0xD69A, DARKGREY = 0x7BEF, NAVY = 0x000F,
}
function screen.clear(c) int(c, "color", "screen.clear", true) end
function screen.text(x, y, s, c, scale)
  int(x, "x", "screen.text"); int(y, "y", "screen.text"); str(s, "text", "screen.text")
  int(c, "color", "screen.text", true); int(scale, "scale", "screen.text", true)
end
function screen.text_width(s, scale)
  str(s, "text", "screen.text_width"); int(scale, "scale", "screen.text_width", true)
  return #tostring(s) * 6 * (scale or 2)
end
function screen.rect(x, y, w, h, c, fill)
  int(x, "x", "screen.rect"); int(y, "y", "screen.rect"); int(w, "w", "screen.rect")
  int(h, "h", "screen.rect"); int(c, "color", "screen.rect", true)
end
function screen.circle(x, y, r, c, fill)
  int(x, "x", "screen.circle"); int(y, "y", "screen.circle"); int(r, "r", "screen.circle")
  int(c, "color", "screen.circle", true)
end
function screen.line(x1, y1, x2, y2, c)
  int(x1, "x1", "screen.line"); int(y1, "y1", "screen.line"); int(x2, "x2", "screen.line")
  int(y2, "y2", "screen.line"); int(c, "color", "screen.line", true)
end
function screen.pixel(x, y, c)
  int(x, "x", "screen.pixel"); int(y, "y", "screen.pixel"); int(c, "color", "screen.pixel", true)
end
function screen.rgb(r, g, b)
  int(r, "r", "screen.rgb"); int(g, "g", "screen.rgb"); int(b, "b", "screen.rgb")
  return ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3)
end
function screen.width() return W end
function screen.height() return H end
function screen.buffered(on) return true end
function screen.show() end
function screen.direct(on) end
function screen.overdrawn() return false end
function screen.brightness(v) int(v, "level", "screen.brightness") end

local keys = {}
local KEY_NAMES = { up = 1, down = 1, left = 1, right = 1, enter = 1, space = 1, backspace = 1,
  tab = 1, shift = 1, ctrl = 1, fn = 1, alt = 1, opt = 1 }
function screen.off_keys(list)
  if list == nil then return end
  if type(list) ~= "table" then fail(2, "bad argument #1 to 'off_keys' (table expected)") end
  for _, name in ipairs(list) do
    if type(name) ~= "string" or (#name ~= 1 and not KEY_NAMES[name]) then
      fail(2, "bad argument #1 to 'off_keys' (unknown key name)")
    end
  end
end
function keys.down(name)
  str(name, "name", "keys.down")
  if #name ~= 1 and not KEY_NAMES[name] then fail(2, "bad argument #1 to 'keys.down' (unknown key name)") end
  return math.random() < 0.05
end

local sound = {}
function sound.tone(f, ms) int(f, "freq", "sound.tone"); int(ms, "ms", "sound.tone", true) end
function sound.volume(v) int(v, "level", "sound.volume") end
function sound.stop() end

local led = {}
function led.set(r, g, b) int(r, "r", "led.set"); int(g, "g", "led.set"); int(b, "b", "led.set") end
function led.brightness(v) int(v, "level", "led.brightness") end
-- As led_timing.h: 50 to 5000 ns in steps of 25.
local led_ns = { 300, 900, 900, 300 }
function led.timing(...)
  if select("#", ...) > 0 then
    local new = { ... }
    for i = 1, 4 do int(new[i], "time " .. i, "led.timing") end
    for i = 1, 4 do
      if new[i] < 50 or new[i] > 5000 then return nil, "out of range" end
      new[i] = (new[i] + 12) // 25 * 25
    end
    led_ns = new
  end
  return led_ns[1], led_ns[2], led_ns[3], led_ns[4]
end

-- Low-level backlight and panel (ADR 0032): argument checks and plausible
-- answers; the effect itself needs the device.
local backlight = {}
local bl = { mode = "default", freq = 256, bits = 9, duty = 512, hpoint = 0 }
function backlight.pwm(freq, bits, duty, hpoint)
  int(freq, "freq", "backlight.pwm"); int(bits, "bits", "backlight.pwm"); int(duty, "duty", "backlight.pwm")
  int(hpoint, "hpoint", "backlight.pwm", true)
  if freq < 1 or bits < 1 or bits > 14 or duty < 0 or (hpoint or 0) < 0 then return nil, "out of range" end
  if freq > 40000000 >> bits then return nil, "freq x 2^bits over 40 MHz" end -- as the device; no overflow in 32-bit Lua
  bl = { mode = "pwm", freq = freq, bits = bits, duty = math.min(duty, 1 << bits), hpoint = hpoint or 0 }
  return freq
end
function backlight.fade(target, ms)
  int(target, "target", "backlight.fade"); int(ms, "ms", "backlight.fade")
  if bl.mode ~= "pwm" then return nil, "fade needs PWM mode" end
  bl.duty = math.max(0, math.min(target, 1 << bl.bits))
  return true
end
function backlight.gpio(high) bl.mode = high and "high" or "low" end
function backlight.info()
  return { mode = bl.mode, freq = bl.freq, bits = bl.bits, duty = bl.duty, hpoint = bl.hpoint, fading = false }
end
function backlight.default() bl = { mode = "default", freq = 256, bits = 9, duty = 512, hpoint = 0 } end

local lcd = {}
for _, name in ipairs({ "sleep", "display", "idle", "invert", "partial" }) do
  lcd[name] = function() end
end
local function range(v, name, fn, lo, hi)
  int(v, name, fn)
  if v < lo or v > hi then fail(3, ("bad argument '%s' to '%s' (%d..%d)"):format(name, fn, lo, hi)) end
end
function lcd.color_depth(b)
  int(b, "bits", "lcd.color_depth")
  if b ~= 16 and b ~= 18 then fail(2, "bad argument 'bits' to 'lcd.color_depth' (16 or 18)") end
end
function lcd.gamma(c) range(c, "curve", "lcd.gamma", 1, 4) end
function lcd.frame_rate(r) range(r, "rtna", "lcd.frame_rate", 0, 31) end
function lcd.porch(b, f)
  range(b, "back", "lcd.porch", 1, 127)
  if f ~= nil then range(f, "front", "lcd.porch", 1, 127) end
end
function lcd.spi_clock(hz)
  range(hz, "hz", "lcd.spi_clock", 1, 80000000)
  return 80000000 // ((80000000 + hz - 1) // hz)
end
function lcd.status() return math.random(0, 1) == 0 and 0x00000000 or -0x7FF9FC00 end
function lcd.refresh_hz() if math.random() < 0.2 then return nil end return 60.1 end
function lcd.reset() end

-- CPU clock and light sleep (ADR 0033). Light sleep moves the clock on.
local cpu = {}
local CPU_FREQS = { [240] = 1, [160] = 1, [80] = 1, [40] = 1, [20] = 1, [10] = 1, [8] = 1, [5] = 1,
  [4] = 1, [2] = 1, [1] = 1 }
local cpu_mhz = 240
function cpu.freq(mhz)
  int(mhz, "mhz", "cpu.freq")
  if not CPU_FREQS[mhz] then return nil, "not supported" end
  cpu_mhz = mhz
  return mhz
end
function cpu.info()
  return { mhz = cpu_mhz, apb_hz = math.min(cpu_mhz, 80) * 1000000, xtal_mhz = 40,
    supported = "240, 160, 80, 40, 20, 10, 8, 5, 4, 2, 1 MHz" }
end

-- Motion sensor (ADR 0035): argument checks as in api.cpp, and a device lying
-- still with a little noise. A random call fails now and then, as I2C can.
local imu = {}
local IMU_ODR = { 0.78, 1.56, 3.12, 6.25, 12.5, 25, 50, 100, 200, 400, 800, 1600, 3200 }
local function imu_default()
  return { acc = true, gyro = true, temp = true, power_save = false,
    acc_odr = 100, acc_range = 8, acc_bwp = 2, acc_perf = true,
    gyro_odr = 200, gyro_range = 2000, gyro_bwp = 2, gyro_perf = true, gyro_noise = false,
    steps = false, motion = false, n = 0 }
end
local im = imu_default()
local function imu_odr(hz, fn, lo, hi)
  if type(hz) ~= "number" then fail(3, ("bad argument 'odr' to '%s' (number expected, got %s)"):format(fn, type(hz))) end
  for i = lo, hi do
    if math.abs(hz - IMU_ODR[i]) <= IMU_ODR[i] * 0.005 + 0.01 then return IMU_ODR[i] end
  end
  fail(3, ("bad argument 'odr' to '%s' (%s..%s Hz)"):format(fn, IMU_ODR[lo], IMU_ODR[hi]))
end
local function one_of(v, list, name, fn)
  int(v, name, fn)
  for _, o in ipairs(list) do if v == o then return end end
  fail(3, ("bad argument '%s' to '%s' (%s)"):format(name, fn, table.concat(list, ", ")))
end
local function imu_fails() if math.random() < 0.002 then return true end end
function imu.accel(odr, rng, bwp, perf)
  local hz = imu_odr(odr, "imu.accel", 1, 12)
  one_of(rng, { 2, 4, 8, 16 }, "range", "imu.accel")
  range(bwp, "bwp", "imu.accel", 0, 7)
  if imu_fails() then return nil, "i2c error" end
  im.acc_odr, im.acc_range, im.acc_bwp, im.acc_perf = hz, rng, bwp, perf and true or false
  return true
end
function imu.gyro(odr, rng, bwp, perf, noise)
  local hz = imu_odr(odr, "imu.gyro", 6, 13)
  one_of(rng, { 125, 250, 500, 1000, 2000 }, "range", "imu.gyro")
  range(bwp, "bwp", "imu.gyro", 0, 3)
  if imu_fails() then return nil, "i2c error" end
  im.gyro_odr, im.gyro_range, im.gyro_bwp = hz, rng, bwp
  im.gyro_perf, im.gyro_noise = perf and true or false, noise and true or false
  return true
end
function imu.power(acc, gyro, temp, ps)
  if imu_fails() then return nil, "i2c error" end
  im.acc, im.gyro, im.power_save = acc and true or false, gyro and true or false, ps and true or false
  if temp == nil then im.temp = true else im.temp = temp and true or false end
  return true
end
function imu.feature(name, on)
  str(name, "name", "imu.feature")
  if name ~= "steps" and name ~= "motion" then
    fail(2, ("bad argument 'name' to 'imu.feature' (invalid option '%s')"):format(tostring(name)))
  end
  if imu_fails() then return nil, "i2c error" end
  im[name] = on and true or false
  return true
end
function imu.read()
  if imu_fails() then return nil, "i2c error" end
  local function n(s) return (math.random() - 0.5) * s end
  return n(0.004), n(0.004), 1 + n(0.004), n(0.2), n(0.2), n(0.2)
end
function imu.temp() if im.temp then return 27.5 + math.random() end return nil end
function imu.events()
  if imu_fails() then return nil, "i2c error" end
  if im.steps and math.random() < 0.05 then im.n = im.n + 1 end
  local moved = im.motion and math.random() < 0.02
  return im.n, moved, im.motion and not moved and math.random() < 0.01
end
function imu.info()
  local t = { chip = "BMI270", addr = 0x68, chip_id = 0x24, err = 0, status = 0x0C }
  for k, v in pairs(im) do if k ~= "n" then t[k] = v end end
  return t
end
function imu.reset() im = imu_default(); return true end

-- What the app declared: its "-- network: wifi|https" header line (ADR 0017).
local network = "none"
do
  local f = io.open(app_dir .. "/main.lua", "r")
  if f then
    for _ = 1, 10 do
      local line = f:read("l")
      if not line or not line:match("^%-%-") then break end
      local level = line:lower():match("^%-%-%s*network%s*:?%s*(%a+)")
      if level then network = level break end
    end
    f:close()
  end
end

local now_ms, exit_requested = 0, false

-- LoRa radio (ADR 0036, 0038): argument checks and limits as in api.cpp and
-- lora_logic.h, noise on the band, and a packet now and then. Starting fails
-- once in a while, as with no cap plugged in.
local lora = {}
local LORA_BWS = { 7.8, 10.4, 15.6, 20.8, 31.25, 41.7, 62.5, 125, 250, 500 }
local LORA_RANGES = { freq = { 150, 960 }, sf = { 5, 12 }, cr = { 5, 8 }, sync = { 0, 255 },
  preamble = { 6, 65535 }, ldro = { 0, 2 }, power = { -9, 22 }, ocp = { 20, 140 } }
local LORA_FLAGS = { crc = true, iq = true, boost = true }
local lr = { mode = "off" }
local function lora_default()
  return { mode = "standby", armed = false, tx_end = 0, preambles = 0, packets = 0, crc_errors = 0, sent = 0,
    set = { freq = 915.0, bw = 125, sf = 9, cr = 5, sync = 0x12, preamble = 8, crc = true, iq = false,
      boost = false, ldro = 2, power = -7, ocp = 140 } }
end
local function lora_settle() -- a finished transmission goes back to what it was
  if lr.mode == "tx" and now_ms >= lr.tx_end then lr.mode = lr.after; lr.sent = lr.sent + 1 end
end
local function lora_not_ready()
  lora_settle()
  if lr.mode == "off" then return "not started" end
  if lr.mode == "tx" then return "sending" end
  if math.random() < 0.002 then return "radio: no answer" end
end
local function lora_num(v, name, fn)
  if type(v) ~= "number" then fail(3, ("bad argument '%s' to '%s' (number expected, got %s)"):format(name, fn, type(v))) end
end
function lora.start()
  lr = { mode = "off" }
  if math.random() < 0.1 then return nil, "no lora module" end
  lr = lora_default()
  return true
end
function lora.stop() lr = { mode = "off" } end
function lora.set(name, v)
  str(name, "name", "lora.set")
  if LORA_FLAGS[name] then
    if type(v) == "number" then v = v ~= 0 end
    if type(v) ~= "boolean" then fail(2, "bad argument #2 to 'set' (number expected)") end
  elseif name == "bw" then
    lora_num(v, "value", "lora.set")
    local found = false
    for _, b in ipairs(LORA_BWS) do if math.abs(b - v) < 0.05 then found = b end end
    if not found then return nil, "out of range" end
    v = found
  elseif LORA_RANGES[name] then
    lora_num(v, "value", "lora.set")
    local r = LORA_RANGES[name]
    if v < r[1] or v > r[2] or (name ~= "freq" and v ~= math.floor(v)) then return nil, "out of range" end
  else
    fail(2, ("bad argument #1 to 'set' (invalid option '%s')"):format(tostring(name)))
  end
  local err = lora_not_ready()
  if err then return nil, err end
  lr.set[name] = v
  return true
end
function lora.receive() local e = lora_not_ready(); if e then return nil, e end lr.mode = "rx"; return true end
function lora.standby() local e = lora_not_ready(); if e then return nil, e end lr.mode = "standby"; return true end
function lora.rssi()
  local e = lora_not_ready() or (lr.mode ~= "rx" and "not receiving")
  if e then return nil, e end
  return -118 + math.random(0, 12) / 2
end
function lora.sweep(start, step, n, dwell)
  lora_num(start, "start_mhz", "lora.sweep"); lora_num(step, "step_mhz", "lora.sweep")
  range(n, "count", "lora.sweep", 1, 32)
  if dwell ~= nil then range(dwell, "dwell_us", "lora.sweep", 100, 10000) end
  local last = start + step * (n - 1)
  if start < 150 or start > 960 or last < 150 or last > 960 then return nil, "out of range" end
  local e = lora_not_ready()
  if e then return nil, e end
  lr.mode = "standby"
  local t = {}
  for k = 1, n do t[k] = -115 + math.random(0, 20) / 2 + (math.random() < 0.05 and 40 or 0) end
  return t
end
function lora.packet()
  lora_settle()
  if lr.mode ~= "rx" or math.random() > 0.02 then return nil end
  local b, ok = {}, math.random() > 0.2
  for k = 1, math.random(0, 255) do b[k] = string.char(math.random(0, 255)) end
  lr.packets, lr.preambles = lr.packets + 1, lr.preambles + 1
  if not ok then lr.crc_errors = lr.crc_errors + 1 end
  return table.concat(b), { rssi = -90.5, snr = 6.25, signal = -91.0, freq_error = -812.5, crc_ok = ok, ms = now_ms }
end
local function lora_air(n)
  local x = lr.set or lora_default().set
  local sym = (1 << x.sf) / x.bw
  local ldro = x.ldro == 1 or (x.ldro == 2 and sym >= 16)
  local bits = 8 * n + (x.crc and 16 or 0) - 4 * x.sf + (x.sf <= 6 and 0 or 8) + 20
  local per = 4 * (ldro and x.sf - 2 or x.sf)
  return (x.preamble + (x.sf <= 6 and 6.25 or 4.25) + 8 + math.ceil(math.max(0, bits) / per) * x.cr) * sym
end
function lora.airtime(n) range(n, "bytes", "lora.airtime", 1, 255); return lora_air(n) end
function lora.arm(v, no_switch)
  lr.armed = false
  if not v then return true end
  if lr.mode == "off" then return nil, "not started" end
  if not no_switch and math.random() < 0.2 then return nil, "no antenna switch" end
  lr.armed = true
  return true
end
function lora.send(data)
  str(data, "data", "lora.send")
  data = tostring(data)
  local e = lora_not_ready()
  if e then return nil, e end
  local x = lr.set
  if not lr.armed then return nil, "not armed" end
  if x.freq < 902 + x.bw / 500 or x.freq > 928 - x.bw / 500 then return nil, "outside 902-928 MHz" end
  if x.bw < 500 and x.power > -7 then return nil, "too much power" end
  if #data < 1 or #data > 255 then return nil, "1 to 255 bytes" end
  local ms = lora_air(#data)
  if ms > 5000 then return nil, "over 5 s on the air" end
  lr.after, lr.mode, lr.tx_end = lr.mode, "tx", now_ms + ms
  return ms
end
function lora.status()
  lora_settle()
  local chip = { off = "?", standby = "stdby_rc", rx = "rx", tx = "tx" }
  return { mode = lr.mode, chip_mode = chip[lr.mode], raw = 0x52, errors = math.random() < 0.02 and 0x20 or 0,
    armed = lr.armed or false, preambles = lr.preambles or 0, headers = lr.preambles or 0, header_errors = 0,
    crc_errors = lr.crc_errors or 0, packets = lr.packets or 0, dropped = 0, sent = lr.sent or 0, send_errors = 0 }
end
function lora.info()
  if lr.mode == "off" then return nil, "not started" end
  local t = { chip = "SX1262", version = "SX1261 V2D 2D02", module = "Cap LoRa-1262" }
  for k, v in pairs(lr.set) do t[k] = v end
  local sym = (1 << t.sf) / t.bw
  t.ldro_on = t.ldro == 1 or (t.ldro == 2 and sym >= 16)
  return t
end
function lora.registers(addr, n)
  range(addr, "addr", "lora.registers", 0, 0x0FFF)
  if n ~= nil then range(n, "count", "lora.registers", 1, 16) end
  if lr.mode == "off" then return nil, "not started" end
  return string.rep("\x14", n or 1)
end

-- GPS receiver (ADR 0039): argument checks and limits as in api.cpp and
-- gps_logic.h, a made-up sky and a position in the middle of the ocean. It takes a
-- while to find a position, and now and then nothing answers, as with no cap.
local gps = {}
local GPS_RANGES = { motion = { 0, 7 }, gsv = { 0, 9 }, gst = { 0, 9 }, vtg = { 0, 9 }, gll = { 0, 9 }, zda = { 0, 9 },
  fix_mode = { 1, 3 }, min_sats = { 1, 50 }, max_sats = { 1, 50 }, min_cn0 = { 0, 60 }, min_elev = { 0, 90 } }
local GPS_FLAGS = { gps = true, galileo = true, waas = true }
local GPS_OWN = { fix_mode = 3, min_sats = 3, max_sats = 32, min_cn0 = 10, min_elev = 5 }
local gr = { state = "off" }
local function gps_age() return (now_ms - gr.t0) end
local function gps_age_or(d) return gr.t0 and now_ms - gr.t0 or d end
local function gps_running() return gr.state ~= "off" and not gr.dead and gps_age() > 500 end
function gps.start()
  gr = { state = "off" }
  if math.random() < 0.02 then return nil, "not enough memory" end
  gr = { state = "on", dead = math.random() < 0.15, t0 = now_ms, fix_at = 6000, blocked = 0,
    set = { gps = true, galileo = true, waas = false, rate = 1, motion = 0, gsv = 1, gst = 1, vtg = 0, gll = 0, zda = 0 } }
  return true
end
function gps.stop() gr = { state = "off" } end
function gps.set(name, v)
  str(name, "name", "gps.set")
  if GPS_FLAGS[name] then
    if type(v) == "number" then v = v ~= 0 end
    if type(v) ~= "boolean" then fail(2, "bad argument #2 to 'set' (number expected)") end
  elseif name == "rate" then
    if v ~= 1 and v ~= 2 and v ~= 5 and v ~= 10 then return nil, "out of range" end
  elseif GPS_RANGES[name] then
    if type(v) ~= "number" then fail(2, "bad argument #2 to 'set' (number expected)") end
    local r = GPS_RANGES[name]
    if v < r[1] or v > r[2] or v ~= math.floor(v) then return nil, "out of range" end
  else
    fail(2, ("bad argument #1 to 'set' (invalid option '%s')"):format(tostring(name)))
  end
  if gr.state == "off" then return nil, "not started" end
  if not gps_running() then return nil, "no gps module yet" end
  if GPS_OWN[name] and not gr.set[name] then return nil, "the module hasn't said" end
  if (name == "gps" and not v and not gr.set.galileo) or (name == "galileo" and not v and not gr.set.gps) then
    return nil, "needs gps or galileo"
  end
  gr.set[name] = GPS_FLAGS[name] and v or math.tointeger(v)
  return true
end
function gps.settings()
  if gr.state == "off" then return nil, "not started" end
  if gps_running() and gps_age() > 1500 and not gr.set.fix_mode then
    for k, v in pairs(GPS_OWN) do gr.set[k] = v end
  end
  local t = {}
  for k, v in pairs(gr.set) do t[k] = v end
  return t
end
function gps.restart(kind)
  if kind ~= "hot" and kind ~= "warm" and kind ~= "cold" then
    fail(2, ("bad argument #1 to 'restart' (invalid option '%s')"):format(tostring(kind)))
  end
  if gr.state == "off" then return nil, "not started" end
  if not gps_running() then return nil, "no gps module yet" end
  gr.t0, gr.fix_at = now_ms, kind == "hot" and 1000 or 6000
  return true
end
function gps.fix()
  if not gps_running() or gps_age() < 2500 then return nil end
  local f = { seq = now_ms * gr.set.rate // 1000, valid = gps_age() > gr.fix_at, held = false, quality = 0, mode = "N", dims = 1, used = 0,
    age_ms = now_ms % (1000 // gr.set.rate) }
  if gps_age() > 3000 then f.time, f.date = "12:34:56", "2023-11-14" end
  if f.valid and math.random() < 0.02 then f.valid, f.held = false, true end
  if f.valid then
    f.quality, f.mode, f.dims, f.used = 1, "A", 3, 9
    if math.random() < 0.1 then f.quality, f.mode = 6, "E" end -- an old one carried on
    f.lat_e7, f.lon_e7 = math.random(-300, 300), -300000000 + math.random(-300, 300)
    f.alt, f.geoid, f.speed = 12.5, -8.1, math.random() * 2
    if math.random() < 0.7 then f.course = math.random() * 360 end
    f.pdop, f.hdop, f.vdop = 1.6, 0.8, 1.4
    if gr.set.gst > 0 then f.rms, f.err_lat, f.err_lon, f.err_alt = 4.2, 1.8, 1.5, 3.9 end
  end
  return f
end
function gps.sats()
  local t = {}
  if not gps_running() or gps_age() < 2500 or gr.set.gsv == 0 then return t end
  local function add(sys, id)
    local cn0 = math.random(0, 48)
    local v = { sys = sys, id = id, cn0 = cn0 < 12 and 0 or cn0, used = cn0 > 25 }
    if math.random() < 0.9 then v.elev, v.az = math.random(0, 90), math.random(0, 359) end
    t[#t + 1] = v
  end
  if gr.set.gps then for k = 1, 11 do add("GPS", k * 2) end end
  if gr.set.galileo then for k = 1, 9 do add("Galileo", k * 3) end end
  if gr.set.waas then add("WAAS", 131); add("WAAS", 133) end
  return t
end
function gps.line()
  if not gps_running() or math.random() > 0.3 then return nil end
  local x = math.random()
  if x < 0.05 then return "$PCAS06,0*1B", "sent" end
  if x < 0.08 then return "$GNGGA,1234\"%s", "damaged" end
  return "$GPGSV,3,1,11,02,44,188,47,04,21,042,39,06,49,329,44,08,10,120,,1*6A", "ok"
end
function gps.status()
  if gr.state == "off" then
    return { state = "off", busy = false, held = false, baud = 115200, bytes = 0, lines = 0, damaged = 0, blocked = 0,
      refused = 0, unanswered = 0, since_ms = 0 }
  end
  local run = gps_running()
  if run and math.random() < 0.001 then gr.blocked = gr.blocked + 1 end
  return { state = run and "running" or (gps_age() > 11000 and "silent" or "searching"), busy = gps_age() < 1500, held = false,
    baud = 115200, bytes = gps_age() // 2, lines = gps_age() // 100, damaged = 0, blocked = gr.blocked, refused = 0,
    unanswered = 0, first_fix_ms = run and gps_age() > gr.fix_at and gr.fix_at or nil, since_ms = gps_age() }
end
-- The orbit data option (ADR 0040).
local assist_on = false
function gps.assist(v)
  if v ~= nil then
    if type(v) ~= "boolean" then fail(2, "bad argument #1 to 'assist' (boolean expected)") end
    if math.random() < 0.02 then return nil, "could not save" end
    assist_on = v
    return true
  end
  local have = assist_on and gps_running() and gps_age() > 2000 and math.random() < 0.9
  return { on = assist_on, place = assist_on and math.random() < 0.5, satellites = have and 31 or 0,
    age_min = have and 12 or nil, sent = have and 31 or 0, accepted = have and 30 or 0,
    why = assist_on and gps_age_or(0) > 2000 and not have and "orbits too old" or "" }
end
function gps.info()
  if gr.state == "off" then return nil, "not started" end
  if gps_age() < 2000 then return { software = "", hardware = "", chip = "", systems = "", signals = "", antenna = "" } end
  return { software = "URANUS6,V6.1.0.0", hardware = "AT6668,0000000000000", chip = "AT6668-6X", systems = "GE",
    signals = "00000081,GPS,GAL", antenna = "OK" }
end

-- Wi-Fi radio settings (ADR 0034): argument checks and made-up readings. The
-- simulated radio is on and connected when the app declares a network.
local wifi = {}
local wf = { on = network ~= "none", tx = 20, ps = "min", proto = "bgn", bw = 20, listen = 3, scan = nil }
local function wifi_off() if not wf.on then return nil, "wi-fi is off" end end
local function wifi_offline() if not wf.on then return nil, "not connected" end end
local function option(v, list, name, fn)
  str(v, name, fn)
  for _, o in ipairs(list) do if v == o then return end end
  fail(3, ("bad argument '%s' to '%s' (invalid option '%s')"):format(name, fn, tostring(v)))
end

-- The microphone (ADR 0042): a made-up room. Sometimes it doesn't start, the
-- codec stays silent or the SD card fails.
local mic = {}
local MIC_RANGES = { gain = { 0, 30, 3 }, scale = { 0, 42, 6 }, volume = { -95.5, 32, 0.5 }, cut1 = { 0, 31, 1 }, cut2 = { 0, 31, 1 },
  auto_max = { 0, 15, 1 }, auto_min = { 0, 15, 1 }, auto_step = { 0, 15, 1 }, gate = { -1, 15, 1 }, gate_wait = { 0, 15, 1 } }
local MIC_FLAGS = { low_cut = true, auto = true, low_power = true }
local MIC_RATES = { [8000] = true, [11025] = true, [16000] = true, [22050] = true, [32000] = true, [44100] = true, [48000] = true }
local function mic_defaults()
  return { gain = 24, scale = 24, volume = 0.0, rate = 16000, low_cut = true, cut1 = 12, cut2 = 10, auto = false, auto_max = 11,
    auto_min = 7, auto_step = 5, gate = -1, gate_wait = 0, low_power = false }
end
local mr = { state = "off", set = mic_defaults(), clips = {}, n = 0, lost = 0, name = "", error = "" }
local function mic_wake() mr.state, mr.t0 = "starting", now_ms end
local function mic_now() -- what the firmware's loop would have done by now
  if mr.state == "starting" and now_ms - mr.t0 > 1100 then
    mr.state, mr.silent = "listening", math.random() < 0.05
  elseif mr.state == "beep" and now_ms > mr.beep_end then mic_wake()
  elseif mr.state == "recording" and now_ms - mr.t0 >= 10000 then mic.record(false)
  elseif mr.state == "recording" and math.random() < 0.002 then
    mic.record(false)
    mr.error = "sd card full or not writable"
  elseif mr.state == "playing" and now_ms - mr.t0 > mr.total then mic.play() end
end
local function mic_find(name)
  for k, c in ipairs(mr.clips) do if c.name == name then return c, k end end
end
local function mic_ready()
  mic_now()
  return (mr.state == "listening" or mr.state == "recording") and now_ms - mr.t0 > 80
end
function mic.start()
  if mr.state ~= "off" then return true end
  if math.random() < 0.02 then return nil, "not enough memory" end
  mr.set, mr.lost, mr.name, mr.error = mic_defaults(), 0, "", ""
  mic_wake()
  return true
end
function mic.stop()
  if mr.state == "recording" then mic.record(false) end
  mr.state = "off"
end
function mic.pause(on)
  mic_now()
  if mr.state == "off" then return nil, "not started" end
  if mr.state == "recording" and on then mic.record(false) end
  if on then mr.state = "paused" elseif mr.state == "paused" or mr.state == "playing" then mic_wake() end
  return true
end
function mic.set(name, v)
  str(name, "name", "mic.set")
  local r = MIC_RANGES[name]
  if not r and not MIC_FLAGS[name] and name ~= "rate" then
    fail(2, ("bad argument #1 to 'set' (invalid option '%s')"):format(tostring(name)))
  end
  if type(v) == "boolean" then v = v and 1 or 0 end
  if type(v) ~= "number" then fail(2, "bad argument #2 to 'set' (number expected)") end
  mic_now()
  if mr.state == "off" then return nil, "not started" end
  if mr.state == "recording" then return nil, "recording" end
  if name == "rate" then
    if not MIC_RATES[v] then return nil, "out of range" end
  elseif r and (v < r[1] or v > r[2] or v % r[3] ~= 0) then return nil, "out of range" end
  if math.random() < 0.002 then return nil, "i2c error" end
  if MIC_FLAGS[name] then mr.set[name] = v ~= 0
  elseif name == "volume" then mr.set.volume = v + 0.0
  else mr.set[name] = math.tointeger(v) end
  if name == "rate" and mr.state ~= "paused" and mr.state ~= "playing" then mic_wake() end
  return true
end
function mic.settings()
  local t = {}
  for k, v in pairs(mr.set) do t[k] = v end
  return t
end
function mic.status()
  mic_now()
  local t = { state = mr.state == "beep" and "paused" or mr.state, silent = mr.silent or false, lost = mr.lost, name = mr.name, error = mr.error }
  if mr.state == "recording" then
    t.ms = now_ms - mr.t0
    t.kb, t.peak, t.clipped = t.ms * mr.set.rate // 512000, -30 - math.random() * 5, 0
  elseif mr.state == "playing" then
    t.ms, t.total_ms = now_ms - mr.t0, mr.total
  end
  return t
end
function mic.level()
  if not mic_ready() or mr.silent then return nil end
  local rms = -80 + math.random() * 60
  return { rms = rms, weighted = rms - math.random() * 6, peak = math.min(0, rms + 12), offset = math.random() * 10 - 5, lo = -900, hi = 950,
    clipped = math.random() < 0.02 and 3 or 0 }
end
function mic.wave(n, every)
  int(n, "count", "mic.wave"); int(every, "every", "mic.wave", true)
  every = every or 1
  if n < 1 or n > 1024 then fail(2, "bad argument #1 to 'wave' (1..1024)") end
  if every < 1 or every > 1024 // n then fail(2, "bad argument #2 to 'wave' (count x every is at most 1024)") end
  if not mic_ready() then return nil end
  local t = {}
  for k = 1, n do t[k] = string.pack("<i2", math.random(-900, 900)) end
  return table.concat(t)
end
local function mic_bytes(n, lo, hi)
  local t = {}
  for k = 1, n do t[k] = string.char(math.random(lo, hi)) end
  return table.concat(t)
end
function mic.spectrum(n)
  int(n, "bands", "mic.spectrum")
  if n < 1 or n > 512 then fail(2, "bad argument #1 to 'spectrum' (1..512)") end
  if not mic_ready() then return nil end
  return mic_bytes(n, 0, 255)
end
function mic.tone(from)
  if from ~= nil and (type(from) ~= "number" or from < 0 or from > 3000) then fail(2, "bad argument #1 to 'tone' (0..3000)") end
  if not mic_ready() or math.random() < 0.3 then return nil end
  return 60 + math.random() * (mr.set.rate / 2 - 60), -90 + math.random() * 80
end
function mic.registers(addr, n)
  int(addr, "addr", "mic.registers"); int(n, "count", "mic.registers", true)
  n = n or 1
  if addr < 0 or addr > 0xFF then fail(2, "bad argument #1 to 'registers' (0..0xFF)") end
  if n < 1 or n > 16 or addr + n > 0x100 then fail(2, "bad argument #2 to 'registers' (1..16)") end
  if math.random() < 0.01 then return nil, "i2c error" end
  return mic_bytes(n, 0, 255)
end
function mic.record(on, erase)
  if on == nil or on then
    mic_now()
    if mr.state ~= "listening" then
      return nil, mr.state == "off" and "not started" or mr.state == "starting" and "starting"
        or (mr.state == "paused" or mr.state == "beep") and "paused" or "busy"
    end
    if math.random() < 0.05 then return nil, "sd card full or not writable" end
    mr.n = mr.n + 1
    mr.state, mr.t0, mr.name, mr.error = "recording", now_ms, ("b66_%03d.wav"):format(mr.n), ""
    return mr.name
  end
  if mr.state ~= "recording" then return nil, "not recording" end
  local ms = math.min(10000, now_ms - mr.t0)
  mr.state = "listening"
  if erase or ms == 0 then mr.name = ""; return true end
  table.insert(mr.clips, 1, { name = mr.name, ms = ms, kb = ms * mr.set.rate // 512000 + 1, rate = math.random() < 0.05 and 0 or mr.set.rate,
    gain = mr.set.gain + mr.set.scale - 24 + mr.set.volume, auto = mr.set.auto, peak = -40 + math.random() * 40, lost = 0 })
  mr.clips[25] = nil -- enough to have more than are listed
  return true
end
function mic.clips()
  local t, kb = {}, 0
  for k, c in ipairs(mr.clips) do
    if k <= 20 then t[k] = {}; for n, v in pairs(c) do t[k][n] = v end end
    kb = kb + c.kb
  end
  return t, #mr.clips, kb
end
function mic.envelope(name)
  str(name, "name", "mic.envelope", true)
  if not name then
    if mr.state ~= "recording" then return nil end
    return mic_bytes(math.max(1, math.min(234, (now_ms - mr.t0) * 234 // 10000)), 0, 255)
  end
  local c = mic_find(name)
  if not c or c.rate == 0 then return nil end
  return mic_bytes(math.max(1, c.ms * 234 // 10000), 0, 255)
end
function mic.play(name, boost)
  if name == nil then
    if mr.state == "playing" then mic_wake() end
    return true
  end
  str(name, "name", "mic.play")
  if boost ~= nil and (type(boost) ~= "number" or boost < 0 or boost > 48) then fail(2, "bad argument #2 to 'play' (0..48)") end
  mic_now()
  if mr.state == "off" then return nil, "not started" end
  if mr.state == "recording" then return nil, "recording" end
  local c = mic_find(name)
  if not c or c.rate == 0 then return nil, "no such clip" end
  mr.state, mr.t0, mr.total, mr.name, mr.error = "playing", now_ms, c.ms, name, ""
  return true
end
function mic.erase(name)
  str(name, "name", "mic.erase")
  mic_now()
  if mr.state == "recording" or mr.state == "playing" then return nil, "busy" end
  local c, k = mic_find(name)
  if not c then return nil, "no such clip" end
  if math.random() < 0.05 then return nil, "sd card error" end
  table.remove(mr.clips, k)
  return true
end
function mic.erase_all()
  mic_now()
  if mr.state == "recording" or mr.state == "playing" then return nil, "busy" end
  local n = #mr.clips
  mr.clips = {}
  return n
end
-- A beep stops the microphone; there is none while a clip is recorded or played.
local sim_tone = sound.tone
function sound.tone(f, ms)
  sim_tone(f, ms)
  if mr.state == "starting" or mr.state == "listening" or mr.state == "beep" then
    mr.state, mr.beep_end = "beep", now_ms + (ms or 100) + 60
  end
end
function wifi.radio(on)
  if network == "none" then return nil, "network not declared" end
  wf = { on = on and true or false, tx = 20, ps = "min", proto = "bgn", bw = 20, listen = 3 }
  return true
end
function wifi.tx_power(dbm)
  if type(dbm) ~= "number" then fail(2, "bad argument #1 to 'tx_power' (number expected)") end
  if not wf.on then return wifi_off() end
  if dbm < 2 or dbm > 21 then return nil, "out of range" end
  wf.tx = math.floor(dbm * 4 + 0.5) / 4
  return wf.tx
end
function wifi.power_save(m)
  option(m, { "none", "min", "max" }, "mode", "wifi.power_save")
  if not wf.on then return wifi_off() end
  wf.ps = m; return true
end
function wifi.protocol(p)
  option(p, { "b", "bg", "bgn" }, "proto", "wifi.protocol")
  if not wf.on then return wifi_off() end
  wf.proto = p; return true
end
function wifi.bandwidth(mhz)
  int(mhz, "mhz", "wifi.bandwidth")
  if mhz ~= 20 and mhz ~= 40 then fail(2, "bad argument 'mhz' to 'wifi.bandwidth' (20 or 40)") end
  if not wf.on then return wifi_off() end
  wf.bw = mhz; return true
end
function wifi.listen_interval(n)
  int(n, "beacons", "wifi.listen_interval")
  if n < 1 or n > 100 then fail(2, "bad argument 'beacons' to 'wifi.listen_interval' (1..100)") end
  if not wf.on then return wifi_off() end
  wf.listen = n; return true
end
function wifi.reconnect() if not wf.on then return wifi_off() end return true end
function wifi.info()
  local drops = now_ms // 120000
  if not wf.on then return { on = false, connected = false, drops = drops, joins = 0, last_reason = 0, rejoin_ms = 0 } end
  return { on = true, connected = true, drops = drops, joins = drops + 1, last_reason = drops > 0 and 200 or 0,
    rejoin_ms = drops > 0 and 1500 or 0, ssid = "SimNet", rssi = -50 - math.random(0, 20), channel = 6,
    link_bw = wf.bw, phy = wf.proto:sub(-1), tx_dbm = wf.tx, power_save = wf.ps, protocol = wf.proto,
    bandwidth = wf.bw, listen_interval = wf.listen, ip = "192.168.1.50", gateway = "192.168.1.1" }
end
function wifi.scan()
  if not wf.on then return wifi_offline() end
  wf.scan = now_ms + 2000
  return true
end
function wifi.scan_result()
  if not wf.scan then return nil, "no scan" end
  if now_ms < wf.scan then return nil, "running" end
  wf.scan = nil
  local list = {}
  for k = 1, math.random(0, 16) do list[k] = { ssid = "net" .. k, rssi = -30 - 4 * k, channel = 1 + k % 11 } end
  return list
end
function wifi.ping(ip, timeout)
  str(ip, "ip", "wifi.ping", true); int(timeout, "timeout_ms", "wifi.ping", true)
  if not wf.on then return wifi_offline() end
  if math.random() < 0.1 then return nil, "timeout" end
  return 2 + math.random() * 5
end
function wifi.tcp(host, port)
  str(host, "host", "wifi.tcp"); int(port, "port", "wifi.tcp", true)
  if not wf.on then return wifi_offline() end
  return 10 + math.random() * 20, 30 + math.random() * 40
end
function wifi.download(url, max)
  str(url, "url", "wifi.download"); int(max, "max_bytes", "wifi.download", true)
  if max and (max < 1 or max > 1048576) then fail(2, "bad argument 'max_bytes' to 'wifi.download' (1..1048576)") end
  if url:sub(1, 8) == "https://" and network ~= "https" then return nil, "https not declared" end
  if not wf.on then return wifi_offline() end
  local bytes = max or 262144
  now_ms = now_ms + 300
  return { status = 200, bytes = bytes, head_ms = 900, body_ms = 300 + bytes // 500 }
end
function wifi.default() wf = { on = network ~= "none", tx = 20, ps = "min", proto = "bgn", bw = 20, listen = 3 } end

-- ESP-NOW (ADR 0052): argument checks, and at the other end a yellow display (companions/yellow_display)
-- that answers most of the time.
local espnow = {}
local now = { on = false, channel = 1, inbox = {}, sent = 0, received = 0, burst = 0, burst_until = 0 }
local NOW_RATES = { "1", "2", "5.5", "11", "6", "9", "12", "18", "24", "36", "48", "54", "6.5n", "13n", "19.5n", "26n",
  "39n", "52n", "58.5n", "65n" }
local function now_addr(a, fn)
  str(a, "address", fn, true)
  if a and not a:find("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then fail(3, ("bad argument 'address' to '%s' (an address, or nil for everyone)"):format(fn)) end
end
local function now_answer(data, rate)
  if #data < 8 or data:sub(1, 2) ~= "EL" or #now.inbox > 20 or math.random(8) == 1 then return end
  local kind, rssi = data:sub(4, 4), -math.random(40, 99)
  local body = kind == "H" and string.pack("<I2bbB", 1470, rssi, -95, 1) or kind == "P" and string.pack("<bbBBI4", rssi, -95, 0, 0, 300)
    or kind == "R" and string.pack("<I2I4I4b", now.burst, now.burst * 250, 900000, rssi) or kind == "T" and ""
  if not body then return end
  now.received = now.received + 1
  table.insert(now.inbox, { data:sub(1, 3) .. ({ H = "h", P = "p", R = "r", T = "g" })[kind] .. data:sub(5, 8) .. body,
    { from = "94:E6:86:10:3A:7C", to_all = false, rssi = rssi, noise = -95, rate = rate, channel = now.channel, us = now_ms * 1000 + 4000 } })
  if math.random(40) == 1 then table.insert(now.inbox, { "EL\1K" .. string.pack("<I2BB", 1, 0, 0), now.inbox[#now.inbox][2] }) end
end
function espnow.start(ch)
  int(ch, "channel", "espnow.start")
  if ch < 1 or ch > 11 then return nil, "out of range" end
  now.on, now.channel, wf.on = true, ch, true
  return true
end
function espnow.stop() now.on, wf.on = false, false end
function espnow.channel(ch)
  int(ch, "channel", "espnow.channel")
  if not now.on then return nil, "not started" end
  if ch < 1 or ch > 11 then return nil, "out of range" end
  if math.random(10) == 1 then return nil, "busy" end
  now.channel = ch
  return true
end
function espnow.send(a, d, rate)
  now_addr(a, "espnow.send"); str(d, "data", "espnow.send"); option(rate or "1", NOW_RATES, "rate", "espnow.send")
  if #d < 1 or #d > 1470 then fail(2, "bad argument 'data' to 'espnow.send' (1 to 1470 bytes)") end
  if not now.on then return nil, "not started" end
  if now_ms < now.burst_until or math.random(20) == 1 then return nil, "busy" end
  now.sent = now.sent + 1
  now_answer(d, rate or "1")
  return now_ms * 1000
end
function espnow.message()
  local m = table.remove(now.inbox, 1)
  if m then return m[1], m[2] end
end
function espnow.burst(a, head, bytes, ms, rate)
  now_addr(a, "espnow.burst"); str(head, "head", "espnow.burst"); int(bytes, "bytes", "espnow.burst"); range(ms, "ms", "espnow.burst", 1, 3000)
  option(rate or "1", NOW_RATES, "rate", "espnow.burst")
  if #head > 32 then fail(2, "bad argument 'head' to 'espnow.burst' (at most 32 bytes)") end
  if bytes < #head + 2 or bytes > 1470 then fail(2, "bad argument 'bytes' to 'espnow.burst' (the head and 2 more, up to 1470)") end
  if not now.on then return nil, "not started" end
  now.burst, now.burst_until = math.random(100, 900), now_ms + ms
  return true
end
function espnow.status()
  if not now.on then return { on = false } end
  return { on = true, channel = now.channel, address = "34:85:18:AA:BB:CC", version = 2, max = 1470, sent = now.sent, acked = now.sent,
    failed = 0, received = now.received, dropped = 0, bursting = now_ms < now.burst_until, burst_sent = now.burst, burst_acked = now.burst,
    burst_us = 1000000 }
end

-- crypto.*: the hashes and AES are real, the signatures only look like it (sim_crypto.lua).
local sim_crypto = dofile((arg[0]:match("^(.*/)") or "") .. "sim_crypto.lua")
local crypto = {}
local identity -- this app's public key
local function bytes(v, name, fn, want)
  str(v, name, fn)
  if want and #v ~= want then fail(3, ("bad argument '%s' to '%s' (%d bytes)"):format(name, fn, want)) end
end
local function random_bytes(n)
  local t = {}
  for k = 1, n do t[k] = string.char(math.random(0, 255)) end
  return table.concat(t)
end
function crypto.sha256(d) bytes(d, "data", "crypto.sha256"); return sim_crypto.sha256(d) end
function crypto.hmac(k, d) bytes(k, "key", "crypto.hmac"); bytes(d, "data", "crypto.hmac"); return sim_crypto.hmac(k, d) end
function crypto.aes(k, d, decrypt)
  bytes(k, "key", "crypto.aes", 16); bytes(d, "data", "crypto.aes")
  if #d % 16 ~= 0 then fail(2, "bad argument #2 to 'aes' (a multiple of 16 bytes)") end
  return sim_crypto.aes(k, d, decrypt)
end
function crypto.random(n) range(n, "count", "crypto.random", 1, 64); return random_bytes(n) end
function crypto.identity() return identity end
function crypto.new_identity()
  if lora_not_ready() then return nil, "not started" end
  identity = random_bytes(32)
  return identity
end
function crypto.sign(d)
  bytes(d, "data", "crypto.sign")
  if not identity then return nil, "no identity" end
  return sim_crypto.sign_as(identity, d)
end
function crypto.verify(k, d, sig)
  bytes(k, "public_key", "crypto.verify", 32); bytes(d, "data", "crypto.verify"); bytes(sig, "signature", "crypto.verify", 64)
  return sim_crypto.verify(k, d, sig)
end
function crypto.shared(k)
  bytes(k, "public_key", "crypto.shared", 32)
  if not identity then return nil, "no identity, or a bad key" end
  return sim_crypto.shared_by(identity, k)
end

local net = {}
function net.connected() return false end
function net.get(url, max) str(url, "url", "net.get"); int(max, "max_bytes", "net.get", true)
  if url:sub(1, 8) == "https://" and network ~= "https" then return nil, "https not declared" end
  return nil, "offline (simulator)" end

local files = {} -- real temporary files, so that they don't count as the app's memory
local function fname(n, fn)
  str(n, "name", fn)
  n = tostring(n)
  if n == "" or n:sub(1, 1) == "/" or n:find("..", 1, true) then
    fail(3, "bad argument #1 to '" .. fn .. "' (file name must be relative to the app folder)")
  end
  return n
end
-- storage.*, and private.* (ADR 0051), which is the same in another folder.
local function file_api(lib, dir)
  local api = {}
  local function key(n, fn) return dir .. "/" .. fname(n, lib .. "." .. fn) end
  function api.read(n)
    local f = files[key(n, "read")]
    if not f then return nil end
    f:seek("set")
    return f:read("a")
  end
  function api.write(n, d)
    str(d, "data", lib .. ".write")
    n = key(n, "write")
    if files[n] then files[n]:close() end
    files[n] = assert(io.tmpfile())
    files[n]:write(tostring(d))
    return true
  end
  function api.append(n, d)
    str(d, "data", lib .. ".append")
    n = key(n, "append")
    files[n] = files[n] or assert(io.tmpfile())
    files[n]:seek("end")
    files[n]:write(tostring(d))
    return true
  end
  function api.exists(n) return files[key(n, "exists")] ~= nil end
  return api
end
local DATA_DIR, PRIVATE_DIR = "/sd/files_sakura/apps/x", "/sd/private_sakura/apps/x"
local storage, private = file_api("storage", DATA_DIR), file_api("private", PRIVATE_DIR)

-- io, with the app's own files where storage.* and private.* put them. Those can only
-- be read here, so closing one leaves it for the next reader.
local fake_io = setmetatable({}, { __index = io })
function fake_io.open(path, mode)
  local f = files[path]
  if not f or (mode or "r"):sub(1, 1) ~= "r" then return io.open(path, mode) end
  f:seek("set")
  return { read = function(_, ...) return f:read(...) end, seek = function(_, ...) return f:seek(...) end,
    lines = function(_, ...) return f:lines(...) end, close = function() return true end }
end

local app_memory -- defined below, once the simulator's own memory is known
local sys = { version = 0, version_name = "0.0.0", app_version = "0.0.0",
  app = app_dir:match("([^/]+)/?$"), app_dir = app_dir, data_dir = DATA_DIR, private_dir = PRIVATE_DIR,
  boot = 42 }
function sys.millis() return now_ms end
function sys.micros() return (now_ms * 1000) & 0xFFFFFFFF end
function cpu.light_sleep(ms)
  int(ms, "ms", "cpu.light_sleep")
  if ms < 1 or ms > 1000 then fail(2, "bad argument 'ms' to 'cpu.light_sleep' (1..1000)") end
  now_ms = now_ms + ms
  return ms * 1000
end
function cpu.default() cpu_mhz = 240 end
function sys.sleep(ms) int(ms, "ms", "sys.sleep"); now_ms = now_ms + math.min(ms, 1000) end
function sys.exit() exit_requested = true end
function sys.battery() return 80 end
function sys.battery_mv() return 3900 - now_ms // 60000 end
function sys.temp() return 41.5 end
function sys.memory() return math.floor(app_memory()), MEMORY_LIMIT end
-- A made-up internal heap that shrinks as the app uses memory (plus the
-- allocator's overhead): free, largest free block.
function sys.heap()
  local free = math.max(0, 180 * 1024 - math.floor(app_memory() * 1.15))
  return free, free // 2
end
function sys.utc()  -- nil for the first minute, as before Wi-Fi sets the clock
  if now_ms < 60000 then return nil end
  local s = now_ms // 1000
  return ("2023-11-14T%02d:%02d:%02dZ"):format(s // 3600 % 24, s // 60 % 60, s % 60)
end

local fake_os = { clock = function() return now_ms / 1000 end, time = function() return 1700000000 end }

-- sandbox ---------------------------------------------------------------------
local env = setmetatable({
  screen = screen, keys = keys, sound = sound, led = led, net = net, storage = storage, private = private, sys = sys,
  os = fake_os, io = fake_io, crypto = crypto,
  backlight = backlight, lcd = lcd, cpu = cpu, wifi = wifi, espnow = espnow, imu = imu, lora = lora, gps = gps, mic = mic,
  print = function() end,
}, { __index = _G })
env._G = env

package.path = app_dir .. "/?.lua"
local function app_require(name)
  local path = app_dir .. "/" .. name:gsub("%.", "/") .. ".lua"
  local chunk, err = loadfile(path, "t", env)
  if not chunk then error(err, 2) end
  return chunk()
end
env.require = app_require

collectgarbage("collect")
local baseline = collectgarbage("count") * 1024 -- the simulator's own memory
app_memory = function() return math.max(0, collectgarbage("count") * 1024 - baseline) end

local function guarded(fn, ...)
  local start = os.clock()
  debug.sethook(function()
    if os.clock() - start > CALL_LIMIT_S then error("app froze: one call ran longer than " .. CALL_LIMIT_S .. " s") end
  end, "", 10000)
  local ok, err = xpcall(fn, debug.traceback, ...)
  debug.sethook()
  if not ok then
    io.stderr:write("APP ERROR in " .. app_dir .. ": " .. tostring(err) .. "\n")
    os.exit(1)
  end
  if app_memory() > MEMORY_LIMIT then
    collectgarbage("collect") -- only live data counts
    if app_memory() > MEMORY_LIMIT then
      io.stderr:write(("APP ERROR in %s: uses %d KB of memory, the device allows about %d KB\n")
        :format(app_dir, app_memory() // 1024, MEMORY_LIMIT // 1024))
      os.exit(1)
    end
  end
end

local main, err = loadfile(app_dir .. "/main.lua", "t", env)
if not main then
  io.stderr:write("APP ERROR: " .. tostring(err) .. "\n")
  os.exit(1)
end

guarded(main)
if type(env.on_start) == "function" then guarded(env.on_start) end

-- random keyboard -------------------------------------------------------------
local chars = "abcdefghijklmnopqrstuvwxyz0123456789 ;,./-=[]'\\`ABCXYZ!@#?"
local specials = { "enter", "backspace", "delete", "tab", "up", "down", "left", "right" }
local function random_event()
  local ev = { enter = false, backspace = false, delete = false, tab = false, space = false,
    up = false, down = false, left = false, right = false, fn = false, shift = false,
    ctrl = false, alt = false, opt = false }
  if math.random() < 0.65 then
    local i = math.random(1, #chars)
    ev.char = chars:sub(i, i)
    ev.space = ev.char == " "
  else
    local s = specials[math.random(1, #specials)]
    ev[s] = true
    if s == "up" or s == "down" or s == "left" or s == "right" or s == "delete" then ev.fn = true end
  end
  return ev
end

for _ = 1, frames do
  if exit_requested then break end
  now_ms = now_ms + 33
  if type(env.on_key) == "function" and math.random() < 0.3 then guarded(env.on_key, random_event()) end
  if type(env.on_frame) == "function" then guarded(env.on_frame, 33) end
end
if type(env.on_exit) == "function" then guarded(env.on_exit) end

collectgarbage("collect")
print(("ok: %s ran %d frames, about %d KB of live Lua memory"):format(app_dir, frames, app_memory() // 1024))
return 0
