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

-- Low-level backlight and panel (ADR 0032): argument checks and plausible
-- answers; the effect itself needs the device.
local backlight = {}
local bl = { mode = "default", freq = 256, bits = 9, duty = 512, hpoint = 0 }
function backlight.pwm(freq, bits, duty, hpoint)
  int(freq, "freq", "backlight.pwm"); int(bits, "bits", "backlight.pwm"); int(duty, "duty", "backlight.pwm")
  int(hpoint, "hpoint", "backlight.pwm", true)
  if freq < 1 or bits < 1 or bits > 14 or duty < 0 or (hpoint or 0) < 0 then return nil, "out of range" end
  if freq > 80000000 >> bits then return nil, "freq x 2^bits over 80 MHz" end -- no overflow in 32-bit Lua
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

local net = {}
function net.connected() return false end
function net.get(url, max) str(url, "url", "net.get"); int(max, "max_bytes", "net.get", true)
  if url:sub(1, 8) == "https://" and network ~= "https" then return nil, "https not declared" end
  return nil, "offline (simulator)" end

local files = {}
local storage = {}
local function fname(n, fn)
  str(n, "name", fn)
  n = tostring(n)
  if n == "" or n:sub(1, 1) == "/" or n:find("..", 1, true) then
    fail(3, "bad argument #1 to '" .. fn .. "' (file name must be relative to the app folder)")
  end
  return n
end
function storage.read(n) return files[fname(n, "storage.read")] end
function storage.write(n, d) str(d, "data", "storage.write"); files[fname(n, "storage.write")] = tostring(d); return true end
function storage.append(n, d) str(d, "data", "storage.append"); n = fname(n, "storage.append")
  files[n] = (files[n] or "") .. tostring(d); return true end
function storage.exists(n) return files[fname(n, "storage.exists")] ~= nil end

local app_memory -- defined below, once the simulator's own memory is known
local now_ms, exit_requested = 0, false
local sys = { version = 0, version_name = "0.0.0", app_version = "0.0.0",
  app = app_dir:match("([^/]+)/?$"), app_dir = "/sd/apps/x", data_dir = "/sd/files_sakura/apps/x",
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
  screen = screen, keys = keys, sound = sound, led = led, net = net, storage = storage, sys = sys, os = fake_os,
  backlight = backlight, lcd = lcd, cpu = cpu,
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
local chars = "abcdefghijklmnopqrstuvwxyz0123456789 ;,./-=[]'\\`ABCXYZ!@#"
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
