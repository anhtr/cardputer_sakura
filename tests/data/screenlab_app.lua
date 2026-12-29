-- Runs the real Screen Lab (apps/screenlab) with stand-in hardware for
-- tests/test_screenlab_app.py. Prints one line for each check: its name and "ok" or
-- what went wrong.
-- Usage: lua_run screenlab_app.lua <app folder>

local APP = arg[1]
local now, files, down, tones, sends, bl, panel, direct, refuse, noCard, texts, flips, red, sentAt

local noise, refuseHz = 0, nil
local function none() end
local rgb565 = function(r, g, b) return (r & 0xF8) << 8 | (g & 0xFC) << 3 | b >> 3 end
local function flip() flips[#flips + 1] = now end
-- How much light, 0 to 1, and how long the LED is without power in each round, in us.
local function level() return bl.mode == "high" and 1 or bl.mode == "low" and 0 or bl.duty / (1 << bl.bits) end
local function gap()
  local off = 1 - level()
  return off == 0 and 0 or bl.mode == "low" and 1e9 or off * 1000000 / bl.freq
end
-- A new backlight. The LED loses its color when it is without power for over 20 us.
local function lit(new)
  local was = level()
  bl = new
  if math.abs(level() - was) >= 0.1 then flip() end
  if gap() > 20 then red = false end
end

-- A fresh app on a fresh device.
local function start()
  now, down, tones, sends, texts, flips, files, red, sentAt = 5000, {}, {}, {}, {}, {}, {}, false, 0
  bl, panel, direct, refuse, noCard = { mode = "default", freq = 256, bits = 9, duty = 512, hpoint = 0 }, {}, false, false, false
  package.path = APP .. "/?.lua"
  screen = { WHITE = 65535, BLACK = 0, NAVY = 15, rgb = rgb565, buffered = none, rect = none, line = none, circle = none,
    pixel = none, show = function() sentAt = now end, overdrawn = function() return false end, direct = function(on) direct = on end,
    clear = function() texts = {} if direct then flip() end end,
    text = function(x, y, str)
      assert(math.type(x) == "integer" and math.type(y) == "integer")
      assert(x >= 0 and x + #str * 6 <= 241, "over the edge: " .. str)
      texts[#texts + 1] = str
    end }
  sys = { millis = function() return now end, boot = 1, app_dir = APP, temp = function() return 36.5 end,
    battery_mv = function() -- every part takes its own, and the readings jump by 20 mV either way
      local sending = now - sentAt < 50 and 1 or 0
      return math.floor(3900 - now / 60000 - 12 * level() - (panel.sleep and 0 or 5) - (panel.idle and 0 or 4)
        - (31 - panel.rate) / 5 - 8 * sending + math.random(-noise, noise))
    end }
  sound = { tone = function(f) tones[#tones + 1] = f end }
  keys = { down = function(k) return down[k] or false end }
  storage = { exists = function(n) return files[n] ~= nil end, read = function(n) return files[n] end,
    write = function(n, t) if noCard then return false end files[n] = t return true end,
    append = function(n, t) if noCard then return false end files[n] = files[n] .. t return true end }
  led = { brightness = none, set = function(r, g, b)
    sends[#sends + 1] = { now, r, g, b }
    red = r > 0 and g == 0 and b == 0 and gap() <= 20
  end }
  backlight = {
    pwm = function(freq, bits, duty, hpoint)
      assert(bits >= 1 and bits <= 14 and duty >= 0 and duty <= 1 << bits and hpoint < 1 << bits)
      if refuse or freq > 40000000 >> bits or freq == refuseHz then return nil, "refused" end
      if bl.mode ~= "pwm" or bl.freq ~= freq or bl.bits ~= bits then red = false end -- the pin is let go
      lit { mode = "pwm", freq = freq, bits = bits, duty = duty, hpoint = hpoint }
      return freq
    end,
    gpio = function(high) lit { mode = high and "high" or "low", freq = 0, bits = 9, duty = 0, hpoint = 0 } end,
    fade = function(duty) if bl.mode ~= "pwm" then return nil end bl.duty = duty flip() return true end,
    info = function() return bl end,
    default = function() lit { mode = "default", freq = 256, bits = 9, duty = 512, hpoint = 0 } end }
  lcd = { reset = function() flip() now = now + 200 flip() panel = { sleep = false, display = true, idle = false, invert = false, partial = false, depth = 16,
      gamma = 1, rate = 15, porch = 12, spi = 40000000 } end,
    color_depth = function(b) panel.depth = b end, gamma = function(g) panel.gamma = g end,
    frame_rate = function(v) panel.rate = v end, porch = function(b) panel.porch = b end,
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
  for _, title in ipairs { "READINGS", "TEST", "WAVE", "LED", "POWER", "CHEAT SHEET", "SET", "READINGS" } do
    key { tab = true }
    run(300)
    assert(shows(title), title)
    assert(direct == (title == "TEST"), "direct on " .. title)
  end
  key "?"
  assert(shows "HELP" and shows "READINGS" and shows "page 4 of 9")
  key { tab = true }
  run(300)
  assert(shows "BATTERY" and not shows "HELP")
  key { tab = true }; key "?"
  assert(shows "page 5 of 9" and not direct)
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
  start()
  key { tab = true }; key { tab = true } -- TEST: other pictures
  flips = {}
  for _ = 1, 100 do on_key { char = "b" }; run(40) end
  assert(most(flips, 1000) <= 6, "mixed: " .. most(flips, 1000))
  assert(#flips > 5 and most(flips, 1000) <= 6, "pictures: " .. most(flips, 1000))
  start()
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
  assert(s.freq << s.bits <= 40000000)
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
  assert(commas(head) == 36 and commas(one) == 36 and commas(two) == 36, "columns")
  assert(one:find("mark", 1, true) and two:find("auto", 1, true))
  noCard = true
  key { enter = true }
  assert(rows == 2 and msg:find("card", 1, true))
end)

check("HELP changes no setting but the fade and the reset", function()
  start()
  for _ = 1, 6 do key { tab = true } end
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

local function page(n) for _ = 1, n do key { tab = true } end end

check("LED: finds what the LED lives through, never too fast, and puts everything back", function()
  start()
  key "e"; key "-"; key "-"; key "7" -- some settings of the user's own
  local was = {}
  for k, v in pairs(s) do was[k] = v end
  page(4)
  sends, flips = {}, {}
  key " "
  assert(busy)
  key "1"; key "l"
  assert(msg:find("running", 1, true))
  for _ = 1, 3000 do -- answers the moment it is asked, and hammers in between
    if not busy then break end
    on_key { char = shows "Still red?" and (red and "y" or "n") or "y" }
    run(20)
  end
  assert(not busy, "not done")
  assert(shows "15.6 us" and shows "31.2 us" and shows "30 of 30", table.concat(texts, "|"))
  assert(kept[1] == "no" and kept[2] == "skip" and kept[17] == "yes" and kept[18] == "no" and kept[30] == "yes")
  assert(s.fadeMs == 500, "y changed FADE TIME")
  assert(#flips > 20 and most(flips, 1000) <= 6, most(flips, 1000))
  local at = {}
  for k, v in ipairs(sends) do at[k] = v[1] end
  assert(most(at, 1000) <= 3, "LED " .. most(at, 1000))
  for k, v in pairs(was) do assert(s[k] == v, k) end
  run(1000)
  assert(bl.duty == was.duty and bl.freq == was.freq and sends[#sends][3] == 255 and s.color == 3, "not put back")
  local log_ = files["log_b1.csv"]
  assert(select(2, log_:gsub("led_kept", "")) == 13 and log_:find("led_lost,3%d+,,?[^,]*,?36.5,pwm,16000,16000,8,128,128"), log_)
end)

check("LED: again, other cells, stopping, and a second round", function()
  start()
  page(4)
  key " "; run(500)
  key " "; run(500)
  assert(red == false and shows "Still red?")
  key "n"; run(500) -- the first row is lost
  key { left = true }; run(500) -- back to 256 Hz, 10 %
  key "y"; run(500)
  assert(kept[5] == "yes" and kept[4] == "skip")
  key { up = true }; run(500) -- from 1 kHz up to 256 Hz, 95 %
  key { char = "N", shift = true }; run(500)
  assert(kept[1] == "no")
  key { tab = true }
  assert(not busy and bl.mode == "default" and s.color == 1)
  for _ = 1, 6 do key { tab = true } end
  assert(kept[1] == "no" and shows "6 of 30" == nil and shows " 5 of 30")
  key " "; run(500); key { delete = true }
  assert(not busy and next(kept) == nil)
end)

check("POWER: finds what each thing takes, and puts everything back", function()
  start()
  page(5)
  noise = 20
  math.randomseed(11)
  for k, want in ipairs { 11.2, 6.2, 4, 5, 8 } do
    flips = {}
    key " "
    assert(busy)
    key "3"; key "/"; key { enter = true }
    run(43500)
    assert(not busy and results[k], "not done: " .. k)
    assert(math.abs(results[k].drop - want) < 2.5 and results[k].err < 1.5, k .. ": " .. results[k].drop .. " " .. results[k].err)
    assert(most(flips, 1000) <= 2)
    assert(bl.mode == "default" and panel.rate == 15 and not panel.idle and not panel.sleep and s.ledOn)
    key "/"
  end
  noise = 0
  local rows_ = select(2, files["log_b1.csv"]:gsub("power_test", ""))
  assert(rows_ == 5 and files["log_b1.csv"]:find(",refresh,%d"), rows_)
end)

check("POWER: stopping it any way puts everything back", function()
  for _, way in ipairs { { char = " " }, { tab = true }, { delete = true }, { char = "?" } } do
    for k = 1, 5 do
      start()
      key "1"; key "8"
      page(5)
      for _ = 2, k do key "/" end
      key " "
      run(4000)
      key(way)
      run(600)
      assert(not busy and not panel.idle and not panel.sleep and s.ledOn, "stopped")
      if way.delete then assert(panel.rate == 15 and bl.mode == "default")
      else assert(panel.rate == 14 and bl.freq == 400 and bl.duty == 512, k .. ": " .. panel.rate .. " " .. bl.freq) end
    end
  end
end)

check("POWER: says so when there is nothing to compare", function()
  start()
  hold("e", 6000)
  page(5)
  key " "
  assert(not busy and msg:find("DUTY", 1, true))
end)

check("WAVE follows the settings", function()
  start()
  for _ = 1, 256 do on_key { char = "e" } end
  page(3)
  assert(shows "1.95 ms" and shows "73 %" and shows "no power for 1.95 ms" and shows "16.9 ms, 59.3 a second", table.concat(texts, "|"))
  key { right = true }
  assert(bl.duty == 257)
  key "a"
  assert(shows "always has power")
  key "a"
  assert(shows "LED: no power" and shows "0 %")
  key "a"; key "9"
  assert(shows "17.0 ms")
end)

check("TEST has three pictures, and remembers which", function()
  start()
  page(2); run(1500)
  assert(shows "fps")
  key "b"
  assert(shows "Can you still read this?" and direct)
  run(1500)
  key "h" -- drawn again after a big change
  assert(shows "Can you still read this?")
  page(7)
  assert(shows "Can you still read this?")
  key "b"; key "b"; run(1500)
  assert(picture == 1 and shows "fps")
end)

check("LED: a frequency the chip refuses is not asked about", function()
  start()
  refuseHz = 64000
  page(4)
  key " "
  for _ = 1, 3000 do
    if not busy then break end
    on_key { char = shows "Still red?" and (red and "y" or "n") or "y" }
    run(20)
  end
  refuseHz = nil
  assert(not busy and kept[21] == "none" and kept[25] == "none" and kept[26] == "yes")
  assert(not files["log_b1.csv"]:find(",64000,", 1, true))
  key "y"; key "n"
  assert(s.fadeMs == 500 and kept[30] == "yes")
end)

check("LED: says so when the answers don't add up", function()
  start()
  page(4)
  key " "; run(500)
  key "y"; run(500); key "y"; run(500) -- 256 Hz, long gaps: kept
  key "n"; run(500); key "n"; run(500) -- then a shorter one: lost
  key " "; key { tab = true }
  for _ = 1, 6 do key { tab = true } end
  assert(shows "Mixed")
  key { left = true }; key { right = true } -- pick an answered cell, and ask it again
  assert(shows "Space asks this cell" and kept[1] == "yes")
  key " "; run(500); key "n"
  assert(kept[1] == "no" and kept[2] == "yes")
end)

check("a log file of an older version is left alone", function()
  start()
  local old = "boot,uptime_ms,utc,why\n1,2,3,mark\n"
  local real = io.open
  sys.data_dir = "/data"
  io.open = function(name, ...)
    local n = name:match("^/data/(.*)")
    if not n then return real(name, ...) end
    return files[n] and { read = function() return files[n]:match("^[^\n]*") end, close = none } or nil
  end
  files["log_b1.csv"] = old
  key { enter = true }; key { enter = true }
  io.open = real
  assert(files["log_b1.csv"] == old and select(2, files["log_b1_2.csv"]:gsub("mark", "")) == 2 and not files["log_b1_2_2.csv"])
end)
