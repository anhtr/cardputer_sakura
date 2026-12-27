-- Runs the real LED Lab (apps/led) with stand-in hardware for tests/test_led_app.py.
-- Prints one line for each check: its name and "ok" or what went wrong.
-- Usage: lua_run led_app.lua <app folder>

local APP = arg[1]
local now, files, down, lit, sent, backlight, times

local function none() end
local rgb565 = function(r, g, b) return (r & 0xF8) << 8 | (g & 0xFC) << 3 | b >> 3 end

-- A fresh app on a fresh device. `old`: firmware without led.timing.
local function start(state, old)
  now, down, lit, sent, backlight, times = 5000, {}, { 0, 0, 0 }, {}, 255, { 300, 900, 900, 300 }
  files = { ["state.txt"] = state }
  package.path = APP .. "/?.lua"
  screen = { WHITE = 65535, BLACK = 0, NAVY = 15, rgb = rgb565, buffered = none, clear = none, text = none, rect = none,
    line = none, circle = none, pixel = none, show = none, brightness = function(v) backlight = v end }
  sys = { millis = function() return now end, boot = 1, app_dir = APP, battery_mv = function()
    -- The battery sags 0.15 mV for each mA, and its readings jump by 20 mV either way.
    return math.floor(3900 - now / 60000 - (lit[1] + lit[2] + lit[3]) * 12 / 255 * 0.15 + math.random(-20, 20))
  end }
  sound = { tone = none }
  keys = { down = function(k) return down[k] or false end }
  storage = { read = function(n) return files[n] end, write = function(n, t) files[n] = t return true end,
    exists = function(n) return files[n] ~= nil end, append = function(n, t) files[n] = files[n] .. t return true end }
  led = { brightness = none, set = function(r, g, b) lit = { r, g, b }; sent[#sent + 1] = { now, r, g, b } end }
  if not old then
    led.timing = function(...) if ... then times = { ... } end return table.unpack(times) end
  end
  dofile(APP .. "/main.lua")
  on_start()
end

local function run(ms) for _ = 1, ms // 33 do now = now + 33; on_frame(33) end end
local function key(k) on_key(type(k) == "table" and k or { char = k }); run(33) end
local function hold(c, ms) down[c] = true; on_key { char = c }; run(ms); down[c] = nil; run(33) end

-- The most flashes in any second of `sent`. A flash is the light going up and down again
-- (or down and up) by at least a tenth of the brightest moment: WCAG 2.3.1, but
-- against the LED's own peak, which is stricter.
local function flashesASecond()
  local light, peak = {}, 0
  for k, c in ipairs(sent) do
    light[k] = 200 * c[2] + 600 * c[3] + 160 * c[4]
    peak = math.max(peak, light[k])
  end
  local turns, way, from = {}, 0, light[1]
  for k, v in ipairs(light) do
    if way == 0 then if math.abs(v - from) >= peak / 10 then way = v > from and 1 or -1; from = v; turns[1] = sent[k][1] end
    elseif (v - from) * way > 0 then from = v
    elseif (from - v) * way >= peak / 10 then way, from = -way, v; turns[#turns + 1] = sent[k][1] end
  end
  local most = 0
  for a = 1, #turns do
    local b = a
    while turns[b + 1] and turns[b + 1] - turns[a] < 1000 do b = b + 1 end
    most = math.max(most, (b - a + 1) / 2)
  end
  return most
end

local function check(name, fn)
  local ok, err = pcall(fn)
  print(name .. "|" .. (ok and "ok" or tostring(err)))
end

check("patterns never go over 3 flashes a second", function()
  start()
  for shape = 1, #SHAPES do
    for _, curve in ipairs { false, true } do
      key { delete = true }
      for _ = 2, shape do key "a" end
      if curve then key "g" end
      hold("i", 15000) -- as fast as it goes
      sent = {}
      run(30000)
      local n = flashesASecond()
      assert(n <= 3, SHAPES[s.pat] .. ": " .. n)
      assert(s.pat == 1 or n > 0.4, SHAPES[s.pat] .. " does nothing")
      assert(flashes() <= 3, "it says " .. flashes())
    end
  end
end)

check("a longer round first, then a pattern with more flashes", function()
  start()
  key "a"
  hold("i", 15000)
  for _ = 1, 3 do key "a" end -- blink to candle
  sent = {}
  run(20000)
  assert(flashesASecond() <= 3)
end)

check("a dim backlight: at most 3 sends in a second, whatever is pressed", function()
  start()
  key "p"
  assert(backlight == 254, backlight)
  sent = {}
  for _, c in ipairs { "z", "1", "d", "a", "r", "p" } do hold(c, 1500); key(c) end
  key "l"
  hold("z", 2000)
  for k = 1, #sent - 3 do assert(sent[k + 3][1] - sent[k][1] >= 1000, "too often") end
  assert(#sent > 10)
end)

check("the limit holds for every setting", function()
  start()
  math.randomseed(7)
  local letters = "1234567890qwertyuiopabcdfghjknvxz"
  for _ = 1, 3000 do
    local at = math.random(#letters)
    key(letters:sub(at, at))
    for _, c in ipairs(sent) do assert(math.max(c[2], c[3], c[4]) <= 64, "over 64") end
    assert(times[1] <= 380 and times[3] >= 580, "bit times")
    sent = {}
  end
end)

check("without the limit up to 255, and back under it", function()
  start()
  key "l"
  hold("1", 8000)
  assert(lit[1] == 255, lit[1])
  hold("z", 3000)
  assert(times[1] > 380)
  key "l"
  run(100)
  assert(lit[1] == 64 and times[1] == 300, lit[1] .. " " .. times[1])
end)

check("the color from version 0.2 is kept", function()
  start("version=1\nmode=hsv\nrgb=24,5,5\nhsv=0,79,24\nrow=3\npattern=1\non=1\nunlimited=0\nscron=1\nscr=9\n")
  run(100)
  assert(lit[1] == 24 and lit[2] == 5 and lit[3] == 5 and backlight == 255)
end)

check("a bad or bright state file is put right", function()
  start("rgb=255,100,0\nhsv=1,2\nround=1\ndot=5\nmsg=a|b\nshape=strobe\nkelvin=99999\n")
  run(100)
  assert(lit[1] == 64 and lit[2] == 25 and s.round == 3.0 and s.dot == 200 and s.msg == "SOS" and s.pat == 1 and s.kelvin == 0)
end)

check("color, pattern and message come back", function()
  start()
  key "3"; key "b"; key "g"; key "m"
  for c in ("hi 73"):gmatch(".") do key(c) end
  key { enter = true }
  on_exit()
  local kept, want = files["state.txt"], { s.r, s.g, s.b }
  start(kept)
  assert(s.r == want[1] and s.g == want[2] and s.b == want[3] and s.bal and s.curve and s.msg == "HI 73" and s.pat == MORSE)
end)

check("Morse has the right dots, dashes and pauses", function()
  start()
  key "m"; key "e"; key "t"; key " "; key "0"; key { enter = true }
  run(roundMs() * 2)
  sent = {}
  local got, ms = "", roundMs()
  run(ms)
  -- Lengths of light and dark, in dots.
  local was, since, list = nil, nil, {}
  for _, c in ipairs(sent) do
    local on_ = c[2] > 0
    if on_ ~= was then
      if since then list[#list + 1] = (was and "" or "-") .. math.floor((c[1] - since) / s.dot + 0.5) end
      was, since = on_, c[1]
    end
  end
  for _, v in ipairs(list) do got = got .. v .. " " end
  local loop = (got .. got):gsub("%s+", " ")
  assert((loop):find("1 -3 3 -7 3 -1 3 -1 3 -1 3 -1 3", 1, true), got)
end)

check("the battery test finds the drop", function()
  start()
  for _ = 1, 4 do key { tab = true } end
  key "l"; hold("3", 6000); hold("2", 6000); hold("1", 6000)
  key " "
  assert(busy)
  key "1" -- changes nothing now
  run(44000)
  assert(not busy and result, "not done")
  assert(math.abs(result.drop - 5.4) < 2.5 and result.err < 1.5, result.drop .. " " .. result.err)
  assert(files["log_b1.csv"]:find("power_test", 1, true))
  local head, row = files["log_b1.csv"]:match("^([^\n]*)\n([^\n]*)")
  assert(select(2, head:gsub(",", "")) == select(2, row:gsub(",", "")), "columns")
end)

check("a stopped battery test leaves the LED as it was", function()
  start()
  for _ = 1, 4 do key { tab = true } end
  key " "; run(3000)
  key { tab = true }
  run(100)
  assert(not busy and lit[1] == 64)
end)

check("firmware without led.timing", function()
  start(nil, true)
  for _ = 1, 5 do key { tab = true } end
  key "/"; key "z"; key { delete = true }
  assert(s.t0h == 300)
end)

check("every white is brightest at the set value", function()
  start()
  for _ = 1, 4 do -- balance and curve, each on and off
    for kelvin = 2000, 10000, 500 do
      while s.kelvin ~= kelvin do key(s.kelvin < kelvin and "7" or "u") end
      assert(math.max(s.r, s.g, s.b) == 64 and hsv[3] == 64, kelvin .. ": " .. s.r .. "," .. s.g .. "," .. s.b)
      assert(kelvin > 3000 or s.r == 64 and lit[1] > lit[2] and lit[2] > lit[3], "not warm")
    end
    key "b"
    if s.bal then key "g" end
  end
end)
