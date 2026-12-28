-- Runs the real Screen Lab (apps/screenlab) with stand-in hardware for
-- tests/test_screenlab_app.py. Prints one line for each check: its name and "ok" or
-- what went wrong.
-- Usage: lua_run screenlab_app.lua <app folder>

local APP = arg[1]
local now, files, down, tones, sends, bl, panel, direct, refuse, noCard, texts, flips

local function none() end
local rgb565 = function(r, g, b) return (r & 0xF8) << 8 | (g & 0xFC) << 3 | b >> 3 end
local function flip() flips[#flips + 1] = now end

-- A fresh app on a fresh device.
local function start()
  now, down, tones, sends, texts, flips, files = 5000, {}, {}, {}, {}, {}, {}
  bl, panel, direct, refuse, noCard = { mode = "default", freq = 256, bits = 9, duty = 512, hpoint = 0 }, {}, false, false, false
  package.path = APP .. "/?.lua"
  screen = { WHITE = 65535, BLACK = 0, NAVY = 15, rgb = rgb565, buffered = none, rect = none, line = none, circle = none,
    pixel = none, show = none, overdrawn = function() return false end, direct = function(on) direct = on end,
    clear = function() texts = {} end,
    text = function(x, y, str)
      assert(math.type(x) == "integer" and math.type(y) == "integer")
      assert(x >= 0 and x + #str * 6 <= 241, "over the edge: " .. str)
      texts[#texts + 1] = str
    end }
  sys = { millis = function() return now end, boot = 1, app_dir = APP, temp = function() return 36.5 end,
    battery_mv = function() return 3900 - now // 60000 end }
  sound = { tone = function(f) tones[#tones + 1] = f end }
  keys = { down = function(k) return down[k] or false end }
  storage = { exists = function(n) return files[n] ~= nil end, read = function(n) return files[n] end,
    write = function(n, t) if noCard then return false end files[n] = t return true end,
    append = function(n, t) if noCard then return false end files[n] = files[n] .. t return true end }
  led = { brightness = none, set = function(r, g, b) sends[#sends + 1] = { now, r, g, b } end }
  backlight = {
    pwm = function(freq, bits, duty, hpoint)
      assert(freq << bits <= 80000000 and bits >= 1 and bits <= 14 and duty >= 0 and duty <= 1 << bits and hpoint < 1 << bits)
      if refuse then return nil, "refused" end
      bl = { mode = "pwm", freq = freq, bits = bits, duty = duty, hpoint = hpoint }
      return freq
    end,
    gpio = function(high) bl = { mode = high and "high" or "low", freq = 0, bits = 9, duty = 0, hpoint = 0 } flip() end,
    fade = function(duty) if bl.mode ~= "pwm" then return nil end bl.duty = duty flip() return true end,
    info = function() return bl end,
    default = function() bl = { mode = "default", freq = 256, bits = 9, duty = 512, hpoint = 0 } end }
  lcd = { reset = function() flip() now = now + 200 flip() panel = { sleep = false, display = true, idle = false, invert = false, partial = false, depth = 16,
      gamma = 1, rate = 15, porch = 12, spi = 40000000 } end,
    color_depth = function(b) panel.depth = b end, gamma = function(g) panel.gamma = g end,
    frame_rate = function(r) panel.rate = r end, porch = function(b) panel.porch = b end,
    spi_clock = function(hz) panel.spi = 80000000 // ((80000000 + hz - 1) // hz) return panel.spi end,
    refresh_hz = function() return 59.6 end,
    status = function()
      return 1 << 31 | (panel.sleep and 0 or 1) << 17 | (panel.display and 1 or 0) << 10 | (panel.idle and 1 or 0) << 19
        | (panel.partial and 1 or 0) << 18 | (panel.invert and 0 or 1) << 13 | (panel.depth == 18 and 6 or 5) << 20
        | panel.gamma - 1 << 6
    end }
  for _, name in ipairs { "sleep", "display", "idle", "invert", "partial" } do
    lcd[name] = function(on) panel[name] = on flip() end
  end
  lcd.reset()
  dofile(APP .. "/main.lua")
  on_start()
end

local function run(ms) for _ = 1, ms // 20 do now = now + 20; on_frame(20) end end
local function key(k) on_key(type(k) == "table" and k or { char = k }); run(200) end
local function hold(c, ms) down[c] = true; on_key { char = c }; run(ms); down[c] = nil; run(40) end
local function shows(str) return table.concat(texts, "|"):find(str, 1, true) end
local function most(list, ms) -- the most entries within `ms`
  local n = 0
  for a = 1, #list do
    local b = a
    while list[b + 1] and list[b + 1] - list[a] < ms do b = b + 1 end
    n = math.max(n, b - a + 1)
  end
  return n
end

local function check(name, fn)
  local ok, err = pcall(fn)
  print(name .. "|" .. (ok and "ok" or tostring(err)))
end

check("Tab goes through the pages, ? opens the page's help and Tab goes back", function()
  start()
  for _, title in ipairs { "READINGS", "TEST", "CHEAT SHEET", "SET", "READINGS" } do
    key { tab = true }
    run(300)
    assert(shows(title), title)
    assert(direct == (title == "TEST"), "direct on " .. title)
  end
  key "?"
  assert(shows "HELP" and shows "READINGS" and shows "page 4 of 6")
  key { tab = true }
  run(300)
  assert(shows "BATTERY" and not shows "HELP")
  key { tab = true }; key "?"
  assert(shows "page 5 of 6" and not direct)
  key { tab = true }
  assert(direct)
  on_exit()
  assert(not direct)
end)

check("arrows and letters change the same rows", function()
  start()
  key "/" -- FREQUENCY up
  assert(cursor == 1 and bl.freq == 400 and bl.mode == "pwm", bl.freq)
  key { left = true }
  assert(bl.freq == 256)
  key "."; key { down = true }
  assert(itemName(cursor) == "duty")
  key ","
  assert(bl.duty == 511, bl.duty)
  key "3"; key "2"
  assert(bl.duty == 1024 and bl.bits == 10 and itemName(cursor) == "bits")
  key "-"
  assert(itemName(cursor) == "color" and s.color == 2 and sends[#sends][3] == 0)
  key "["
  assert(s.color == 1)
  key { char = "Q", shift = true }
  assert(bl.freq == 254, bl.freq) -- 1 %
end)

check("a tap is the smallest step, holding takes big ones", function()
  start()
  key "e"
  assert(bl.duty == 511)
  hold("e", 1200)
  assert(bl.duty < 400 and bl.duty > 100, bl.duty)
  hold("e", 5000)
  assert(bl.duty == 0)
  key "3"
  assert(bl.duty == 32, bl.duty) -- lit again at the floor
end)

check("every row does something, and the panel says so", function()
  start()
  for k = 1, N_ITEMS do
    key { delete = true }
    cursor = k
    local name = itemName(k)
    local was, wasBeeps = name == "fade" and faded or s[name], beeps
    key { left = true }
    if name == "beeps" then assert(beeps ~= wasBeeps)
    elseif name == "fade" then assert(faded ~= was)
    elseif name == "phase" then key { right = true }; assert(s.phase == 1)
    else assert(s[name] ~= was, name) end
    run(1200)
    assert(panelFits(), name .. ": the panel differs")
  end
  key { delete = true }
  for k, v in pairs(D) do assert(s[k] == v, k) end
  assert(bl.mode == "default" and beeps)
end)

check("the backlight never goes under 100 Hz", function()
  start()
  key "e"
  hold("q", 5000)
  assert(bl.freq == 100, bl.freq)
  for _ = 1, 20 do key { char = "Q", shift = true } end
  assert(bl.freq == 100, bl.freq)
end)

check("no more than 3 flashes a second, whatever is pressed", function()
  start()
  math.randomseed(3)
  for _, c in ipairs { "s", " ", "a", "f", "h", "d", "g", "x" } do -- hammered and held
    flips = {}
    down[c] = true
    for _ = 1, 100 do on_key { char = c }; run(40) end
    down[c] = nil
    assert(#flips > 5, c .. " does nothing")
    assert(most(flips, 1000) <= 6, c .. ": " .. most(flips, 1000))
  end
  flips = {}
  local all = "s afhdgx"
  for _ = 1, 500 do local at = math.random(#all); on_key { char = all:sub(at, at) }; run(20 * math.random(1, 6)) end
  assert(most(flips, 1000) <= 6, "mixed: " .. most(flips, 1000))
  flips = {}
  for _ = 1, 100 do on_key { delete = true }; run(40) end
  assert(#flips > 10 and most(flips, 1000) <= 6, "Del: " .. most(flips, 1000))
end)

local function sent()
  local at = {}
  for k, v in ipairs(sends) do at[k] = v[1] end
  return at
end

check("the LED's colors don't race while a key is held", function()
  start()
  sends = {}
  hold("-", 5000)
  assert(#sends == 1, #sends)
  for _ = 1, 100 do on_key { char = "m" }; run(40) end
  assert(most(sent(), 1000) <= 6)
end)

check("with a dimmed backlight the LED is sent at most twice a second", function()
  start()
  key "e"
  sends = {}
  hold("p", 3000); hold("0", 3000)
  assert(#sends > 5 and most(sent(), 1000) <= 2, most(sent(), 1000))
  run(1000)
  assert(s.led == 64)
  key { delete = true }
  key "6"; key "s"; key "s" -- up again, but still fading
  sends = {}
  hold("p", 400)
  assert(most(sent(), 1000) <= 2)
end)

check("the LED is sent only when it changes", function()
  start()
  run(1000)
  sends = {}
  run(10000)
  assert(#sends == 0)
end)

check("the limit holds, and comes back", function()
  start()
  hold("7", 3000); hold("0", 5000)
  assert(panel.spi == 40000000 and s.led == 64)
  key "l"
  hold("7", 3000); hold("0", 5000)
  assert(panel.spi == 80000000 and s.led == 255, panel.spi .. " " .. s.led)
  key "l"
  assert(panel.spi == 40000000 and s.led == 64)
end)

check("a refused backlight change is put back", function()
  start()
  key "1"
  refuse = true
  key "1"; key "w"; key "e"; key "5"
  assert(s.freq == 400 and s.bits == 9 and s.duty == 512 and s.phase == 0)
  hold("2", 5000)
  refuse = false
  hold("1", 5000); hold("2", 5000); hold("w", 5000); hold("1", 5000); hold("2", 5000)
  assert(s.freq << s.bits <= 80000000)
end)

check("bits keep the light the same", function()
  start()
  for _ = 1, 256 do on_key { char = "e" } end
  assert(bl.duty == 256, bl.duty)
  hold("2", 3000)
  assert(bl.bits == 14 and bl.duty == 8192, bl.bits .. " " .. bl.duty)
  hold("w", 5000)
  assert(bl.bits == 1 and bl.duty == 1, bl.bits .. " " .. bl.duty)
end)

check("log rows have every column, also on a card that fails", function()
  start()
  key { enter = true }
  run(61000)
  assert(rows == 2, rows)
  local head, one, two = files["log_b1.csv"]:match("^([^\n]*)\n([^\n]*)\n([^\n]*)\n$")
  local function commas(str) return select(2, str:gsub(",", "")) end
  assert(commas(head) == 33 and commas(one) == 33 and commas(two) == 33, "columns")
  assert(one:find("mark", 1, true) and two:find("auto", 1, true))
  noCard = true
  key { enter = true }
  assert(rows == 2 and msg:find("card", 1, true))
end)

check("HELP changes no setting but the fade and the reset", function()
  start()
  for _ = 1, 3 do key { tab = true } end
  for c in ("1qade0-ml"):gmatch(".") do key(c) end
  for k, v in pairs(D) do assert(s[k] == v, k) end
  key " "
  assert(faded)
  key { delete = true }
  assert(not faded)
end)

check("everything fits its place in every state", function()
  start()
  math.randomseed(5)
  local shown = require("rows")
  package.loaded.rows = nil
  local letters = "1234567890-[qwertyuiopasdfghjzxcvm l/,;."
  for k = 1, 4000 do
    local at = math.random(#letters)
    if math.random() < 0.2 then hold(letters:sub(at, at), 600) else key(letters:sub(at, at)) end
    if k % 50 == 0 then key { tab = true } end
    if k % 300 == 0 then key { delete = true } end
    for _, label, name, note in ITEMS:gmatch(ITEM) do
      local value, _, own = shown(name)
      assert(#label <= 9, label)
      assert(#value <= 10, name .. ": " .. value)
      assert(#(own or note) <= 15, name .. ": " .. (own or note))
    end
  end
end)
