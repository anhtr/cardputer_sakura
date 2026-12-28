-- Runs the real Wi-Fi Lab (apps/wifilab) with a stand-in radio and screen for
-- tests/test_wifilab_app.py. Prints one line for each check: its name and "ok" or what
-- went wrong.
-- Usage: lua_run wifilab_app.lua <app folder>

local APP = arg[1]
local W, H = 240, 135
local now, files, down, tones, radio, calls, noCard, dl, covered, pingMs, tcpErr

-- The screen: every pixel, and for the frame that is running the first color of each
-- pixel that it touched, and whether it had another one in between.
local px, before, blinked = {}, {}, {}
local function dot(x, y, c)
  if x < 0 or y < 0 or x >= W or y >= H then return end
  local at = y * W + x
  if before[at] == nil then before[at] = px[at] end
  px[at] = c
  if c ~= before[at] then blinked[at] = true end
end
local function fill(x, y, w, h, c)
  for j = y, y + h - 1 do for i = x, x + w - 1 do dot(i, j, c) end end
end

local GLYPH = {} -- not the real letters, but each byte has its own dots in 5 x 8
for b = 0, 255 do
  GLYPH[b] = {}
  math.randomseed(b)
  for i = 0, 4 do for j = 0, 7 do if b ~= 32 and math.random() < 0.4 then GLYPH[b][#GLYPH[b] + 1] = { i, j } end end end
end

local function ints(...) for _, v in ipairs { ... } do assert(math.type(v) == "integer", "not a whole number") end end

local function fresh() return { on = true, joinAt = now, tx = 20, ps = "min", li = 3, proto = "bgn", bw = 40, drops = 0 } end

local function start()
  now, down, tones, calls, files, noCard, covered, pingMs, tcpErr = 5000, {}, {}, {}, {}, false, false, 4.5, nil
  px, before, blinked = {}, {}, {}
  for at = 0, W * H - 1 do px[at] = 0 end
  dl = { status = 200, bytes = 262144, head_ms = 900, body_ms = 800 }
  radio = fresh()
  package.path = APP .. "/?.lua"
  local function none() error("Wi-Fi Lab draws with text and filled boxes only") end
  screen = { WHITE = 65535, BLACK = 0, NAVY = 15, line = none, circle = none, pixel = none, show = none, clear = none,
    buffered = function() error("the buffer's 32 KB are not there with Wi-Fi on") end,
    rgb = function(r, g, b) return (r & 0xF8) << 8 | (g & 0xFC) << 3 | b >> 3 end,
    overdrawn = function() local was = covered; covered = false; return was end,
    rect = function(x, y, w, h, c, full)
      ints(x, y, w, h, c)
      assert(full and w > 0 and h > 0 and x >= 0 and y >= 0 and x + w <= W and y + h <= H, ("a box off the screen: %d,%d %dx%d"):format(x, y, w, h))
      fill(x, y, w, h, c)
    end,
    text = function(x, y, str, c, scale)
      ints(x, y, c)
      assert(scale == 1 and x >= 0 and x + #str * 6 <= W + 1 and y >= 0 and y + 8 <= H, "over the edge: " .. str)
      for k = 1, #str do for _, d in ipairs(GLYPH[str:byte(k)]) do dot(x + k * 6 - 6 + d[1], y + d[2], c) end end
    end }
  sys = { millis = function() return now end, boot = 1, app_dir = APP, temp = function() return 36.5 end,
    heap = function() return 90000, 31732 end, battery_mv = function() return 4000 - now // 60000 end }
  sound = { tone = function(f) tones[#tones + 1] = f end }
  keys = { down = function(k) return down[k] or false end }
  storage = { exists = function(n) return files[n] ~= nil end,
    write = function(n, t) if noCard then return false end files[n] = t return true end,
    append = function(n, t) if noCard then return false end files[n] = files[n] .. t return true end }
  local function set(name, field, ok)
    return function(v)
      calls[#calls + 1] = name
      if not radio.on then return nil, "wi-fi is off" end
      assert(ok(v), name .. " " .. tostring(v))
      radio[field] = v
      return v
    end
  end
  local function joined() return radio.on and now >= radio.joinAt end
  wifi = {
    radio = function(on) radio = on and fresh() or { on = false, drops = radio.drops }; radio.joinAt = now + 1500 return true end,
    tx_power = set("tx_power", "tx", function(v) return v >= 2 and v <= 21 end),
    power_save = set("power_save", "ps", function(v) return v == "none" or v == "min" or v == "max" end),
    listen_interval = set("listen_interval", "li", function(v) return v >= 1 and v <= 100 end),
    protocol = set("protocol", "proto", function(v) return v == "b" or v == "bg" or v == "bgn" end),
    bandwidth = set("bandwidth", "bw", function(v) return v == 20 or v == 40 end),
    reconnect = function() calls[#calls + 1] = "reconnect"; radio.joinAt = now + 1500 return true end,
    default = function() calls[#calls + 1] = "default"; if radio.on then radio = fresh(); radio.joinAt = now + 1500 end end,
    info = function()
      if not radio.on then return { on = false, connected = false, drops = radio.drops, joins = 0, last_reason = 0, rejoin_ms = 0 } end
      local i = { on = true, connected = joined(), tx_dbm = radio.tx + 0.0, power_save = radio.ps, listen_interval = radio.li,
        protocol = radio.proto, bandwidth = radio.bw, drops = radio.drops, joins = 1, last_reason = 0, rejoin_ms = 1543 }
      if i.connected then i.ssid, i.rssi, i.channel, i.phy, i.link_bw = "home", radio.rssi or -56, 11, "n", 20 end
      return i
    end,
    scan = function() if not joined() then return nil, "not connected" end radio.scanAt = now + 2000 return true end,
    scan_result = function()
      if not radio.scanAt then return nil, "no scan" end
      if now < radio.scanAt then return nil, "running" end
      radio.scanAt = nil
      return { { ssid = "home", rssi = -56, channel = 11 }, { ssid = "", rssi = -70, channel = 6 },
        { ssid = "caf\xC3\xA9 with a very very long name", rssi = -100, channel = 13 }, { ssid = "x", rssi = -101, channel = 1 },
        { ssid = "fifth", rssi = -102, channel = 1 } }
    end,
    ping = function() if not joined() or not pingMs then now = now + 1000 return nil, "timeout" end now = now + 5 return pingMs end,
    tcp = function() if tcpErr then return nil, tcpErr end return 12.5, 41.0 end,
    download = function(_, most) if not dl then return nil, "request failed" end dl.bytes = most; now = now + 900 return dl end,
  }
  dofile(APP .. "/main.lua")
  on_start()
end

local maxBlink = 0
local function run(ms)
  for _ = 1, math.max(1, ms // 20) do
    now, before, blinked = now + 20, {}, {}
    on_frame(20)
    local n = 0
    for at in pairs(blinked) do if px[at] == before[at] then n = n + 1 end end
    maxBlink = math.max(maxBlink, n)
  end
end
local function key(k) on_key(type(k) == "table" and k or { char = k }); run(40) end
local function hold(c, ms) down[c] = true; on_key { char = c }; run(ms); down[c] = nil; run(40) end

-- What the screen says in the row at y, read back through the glyphs of one color.
local function shows(str)
  for y = 0, H - 8 do
    for x = 0, W - #str * 6 do
      local ok = true
      for k = 1, #str do
        local g, c = GLYPH[str:byte(k)], nil
        for _, d in ipairs(g) do
          local p = px[(y + d[2]) * W + x + k * 6 - 6 + d[1]]
          if p == 0 or c and p ~= c then ok = false break end
          c = p
        end
        if ok and c and px[y * W + x + k * 6 - 1] == c then ok = false end -- a filled box, not a letter
        if not ok then break end
      end
      if ok then return true end
    end
  end
  return false
end

-- The screen must be the same as when all of it is drawn again.
local function whole(what)
  run(1100)
  on_key { char = "~" } -- does nothing, but the page is drawn at once
  on_frame(20)
  local was = {}
  for at = 0, W * H - 1 do was[at] = px[at]; px[at] = 0xF81F end
  covered = true
  on_key { char = "~" }
  on_frame(20)
  for at = 0, W * H - 1 do
    assert(was[at] == px[at], what .. ": pixel " .. at % W .. "," .. at // W .. " is left over")
  end
end

local function check(name, fn)
  local ok, err = pcall(fn)
  print(name .. "|" .. (ok and "ok" or tostring(err)))
end

check("nothing blinks while the app is left alone, on any page", function()
  start()
  for n = 1, 3 do
    run(300)
    maxBlink = 0
    for k = 1, 8 do radio.rssi = -50 - k * 7; run(1000) end -- the timer, the battery and the signal change
    assert(maxBlink < 150, "page " .. n .. ": " .. maxBlink .. " pixels go dark and come back in one frame")
    key { tab = true }
  end
end)

check("no key makes the whole screen blink", function()
  start()
  maxBlink = 0
  for c in ("1q2w3e4r5tdslkpo;.,/? "):gmatch(".") do key(c); run(200) end
  for _ = 1, 4 do key { tab = true }; key { down = true }; key { right = true } end
  assert(maxBlink < 6000, maxBlink .. " of 32400 pixels") -- pages in strips: text that stays is drawn again
end)

check("only the changes are sent, and nothing is left over", function()
  start()
  local seed = 7
  for k = 1, 60 do
    seed = seed * 1103515245 + 12345 & 0x7fffffff
    local at = (seed >> 8) % 25 + 1
    if at == 25 then key { tab = true } else key(("1q2w3e4r5tdslk pog;.,/;?"):sub(at, at)) end
    if k % 3 == 0 then whole("after " .. k .. " keys") end
  end
end)

check("the screen is drawn again after the low-battery warning", function()
  start()
  run(100)
  fill(20, 30, 200, 60, 1234)
  covered = true
  run(1100)
  for at = 0, W * H - 1 do assert(px[at] ~= 1234) end
end)

check("Tab goes through the pages, ? opens the page's help and Tab goes back", function()
  start()
  run(40)
  assert(shows "BANDWIDTH")
  key { tab = true }; run(4100)
  assert(shows "NEARBY" and not shows "BANDWIDTH")
  key "?"
  assert(shows "page 4 of 5" and shows "How loud the router is")
  key { tab = true }
  assert(shows "NEARBY")
  key { tab = true }
  assert(shows "CHEAT SHEET" and shows "page 1 of 5")
  key { tab = true }
  assert(shows "BANDWIDTH")
  key "?"
  assert(shows "page 3 of 5")
end)

check("arrows and letters change the same rows", function()
  start()
  key "."; key ","
  assert(itemName(cursor) == "tx" and radio.tx == 18, radio.tx)
  key "1"
  assert(radio.tx == 20)
  key { down = true }; key { left = true }
  assert(radio.ps == "none" and itemName(cursor) == "ps")
  key "2"; key "2"
  assert(radio.ps == "max")
  key { char = "@", shift = true }
  assert(radio.ps == "max" and tones[#tones] == 160) -- the end: a buzz
end)

check("every step of the power is one the radio has, and none is over 20 dBm", function()
  start()
  local real = { [2] = 1, [5] = 1, [7] = 1, [8.5] = 1, [11] = 1, [13] = 1, [14] = 1, [15] = 1, [16.5] = 1, [18] = 1, [20] = 1 }
  key "l" -- not without the limit either
  hold("1", 3000)
  assert(radio.tx == 20)
  local n = 1
  for _ = 1, 15 do
    local was = radio.tx
    key "q"
    assert(real[radio.tx], radio.tx)
    if radio.tx ~= was then n = n + 1 end
  end
  assert(n == 11 and radio.tx == 2, n)
  hold("1", 3000)
  assert(radio.tx == 20)
end)

local function count(name)
  local n = 0
  for _, c in ipairs(calls) do if c == name then n = n + 1 end end
  return n
end

check("LIMIT on protects: 10 beacons at most, and on again puts it back", function()
  start()
  assert(shows == shows and not s.limit)
  hold("3", 3000)
  assert(radio.li == 10, radio.li)
  key "l"
  assert(s.limit)
  hold("3", 3000)
  assert(radio.li == 100, radio.li)
  key "l"
  assert(not s.limit and radio.li == 10, radio.li)
  key "l"; key { delete = true }
  assert(not s.limit and radio.li == 3)
end)

check("LIMIT reads on when it protects", function()
  start()
  for _, name in ipairs { "on", "off" } do
    cursor = 11
    run(1100)
    local P = dofile(APP .. "/page_set.lua")
    assert(P.shown("limit") == name)
    key "l"
  end
end)

check("the app joins again once, after the last change", function()
  start()
  key "e"; key "4"; key "r"; key "r"; key "t"
  assert(count "reconnect" == 0)
  run(1000)
  assert(count "reconnect" == 1, count "reconnect")
  hold("3", 1500)
  run(1000)
  assert(count "reconnect" == 2, count "reconnect")
  key "1"; key "q"; key "w"; run(2000)
  assert(count "reconnect" == 2)
end)

check("Del puts everything back, also a radio that is off", function()
  start()
  for c in ("qwer4tlkd"):gmatch(".") do key(c) end
  assert(s.load and s.limit and not beeps and radio.tx == 18 and radio.li == 2 and radio.bw == 20)
  calls = {}
  key { backspace = true }
  assert(radio.tx == 20 and radio.ps == "min" and radio.li == 3 and radio.proto == "bgn" and radio.bw == 40 and beeps)
  for k, v in pairs(D) do assert(s[k] == v, k) end
  run(1000)
  assert(count "reconnect" == 0)
  key "o"
  assert(not radio.on)
  key "1"; key "2"
  run(1100)
  key { delete = true }
  assert(radio.on and s.tx == #TXS)
end)

check("the tests work, and say so when there is no link", function()
  start()
  key "p"; run(3000)
  assert(ping.lost == 0 and tcpMs == 41 and ping.jitter == 0)
  key "g"
  assert(speed.kbps == 320, speed.kbps)
  key "s"; run(2500)
  assert(#nets == 5)
  key { tab = true }; run(4100)
  assert(shows "-101 dBm" and shows "(no name)" and shows "caf?? with")
  pingMs = nil
  key " "; run(1000)
  assert(ping.lost == 20 and ping.loss == 100 and not ping.avg)
  pingMs, tcpErr = 3, "dns failed"
  key " "; run(1000)
  assert(ping.lost == 0 and not tcpMs)
  dl = nil
  local was = speed
  key "g"
  assert(speed == was)
  key "o"; run(1100)
  local n = #tones
  key "p"; key "s"; key "g"; run(100)
  assert(not burst and not scanning and #tones == n + 3)
end)

check("the load runs, and stops with the key", function()
  start()
  key "d"; run(12000)
  assert(loadN >= 3, loadN)
  key "d"
  assert(loadN == 0)
  run(5000)
  assert(loadN == 0)
end)

check("log rows have every column, also on a card that fails", function()
  start()
  key "p"; run(1000); key "g"; key "s"; run(3000)
  key { enter = true }
  run(61000)
  assert(rows == 2, rows)
  local head, one, two = files["log_b1.csv"]:match("^([^\n]*)\n([^\n]*)\n([^\n]*)\n$")
  local function commas(str) return select(2, str:gsub(",", "")) end
  assert(commas(head) == 45 and commas(one) == 45 and commas(two) == 45, commas(head) .. " " .. commas(one) .. " " .. commas(two))
  assert(one:find("mark", 1, true) and two:find("auto", 1, true))
  noCard = true
  key { enter = true }
  assert(rows == 2 and shows "SD card error")
end)

check("HELP changes no setting but the reset", function()
  start()
  key { tab = true }; key { tab = true }
  for c in ("1q2w3e4r5tdslkog"):gmatch(".") do key(c) end
  assert(#calls == 0 and radio.on and not s.load)
end)

check("everything fits its place in every state", function()
  start()
  local P = dofile(APP .. "/page_set.lua")
  local function fits(what)
    for _, label, name, note in ITEMS:gmatch(ITEM) do
      local value, _, own = P.shown(name)
      assert(#label <= 9 and #value <= 10, what .. name .. ": " .. value)
      assert(#(own or note) <= 15, what .. name .. ": " .. (own or note))
    end
  end
  fits "start "
  radio.rssi, radio.drops = -100, 1234
  loadN, loadBytes, loadMs, s.load, s.limit = 9999, 1 << 30, 700000, true, true
  s.listen, s.tx, s.ps = 8, 4, 3
  info = wifi.info()
  ping, speed = { avg = 1234.56, min = 1000.5, max = 1999.9, first = 1999.9, jitter = 1234.5, lost = 19, loss = 95 }, { kbps = 1234.5, head_ms = 15000 }
  dnsMs, tcpMs = 4999.9, 4999.9
  fits "worst "
  info.last_reason, info.rejoin_ms = 201, 999900
  now = now + 36000000
  run(20); key { tab = true }
  info.last_reason, info.rejoin_ms = 201, 999900
  on_key { char = "~" }; on_frame(20)
end)
