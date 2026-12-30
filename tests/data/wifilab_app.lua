-- Runs the real Wi-Fi Lab (apps/wifilab) with a stand-in radio and screen for
-- tests/test_wifilab_app.py. Prints one line for each check: its name and "ok" or what
-- went wrong.
-- Usage: lua_run wifilab_app.lua <app folder>

local APP = arg[1]
local W, H = 240, 135
local battery, pings -- a check may give the battery a voltage of its own; how many pings were sent
local hw -- what else draws current: light, panel, motion, lora, mhz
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
  radio, battery, pings = fresh(), nil, 0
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
    heap = function() return 90000, 31732 end, battery_mv = function() return battery and battery() or 4000 - now // 60000 end }
  hw = { light = true, panel = true, motion = true, lora = true, mhz = 240 }
  backlight = { gpio = function(on) hw.light = on return true end, default = function() hw.light = true end }
  lcd = { sleep = function(on) hw.panel = not on end }
  imu = { power = function(acc, gyro) hw.motion = acc or gyro return true end, reset = function() hw.motion = true return true end }
  lora = { start = function() return true end, stop = function() hw.lora = false end }
  cpu = { freq = function(mhz) hw.mhz = mhz return mhz end, default = function() hw.mhz = 240 end }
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
    ping = function()
      pings = pings + 1
      if type(pingMs) == "function" then return pingMs() end
      if not joined() or not pingMs then now = now + 1000 return nil, "timeout" end now = now + 5 return pingMs end,
    tcp = function() if tcpErr then return nil, tcpErr end return 12.5, 41.0 end,
    download = function(url, most)
      -- As on the device: https needs more memory than this app leaves free (ADR 0047), and
      -- GitHub's plain http only sends you on to https.
      if url:find("^https:") or url:find("^http://github%.com/") then return nil, "request failed" end
      if type(dl) == "function" then return dl(most) end if not dl then return nil, "request failed" end dl.bytes = most; now = now + 900 return dl end,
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
local function shows(str, atX, atY) -- anywhere, or in one place
  for y = atY or 0, atY or H - 8 do
    for x = atX or 0, atX or W - #str * 6 do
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
  for n = 1, 8 do
    run(4100)
    maxBlink = 0
    for k = 1, 8 do radio.rssi = -50 - k * 7; run(1000) end -- the timer, the battery and the signal change
    assert(maxBlink < 200, "page " .. n .. ": " .. maxBlink .. " pixels go dark and come back in one frame")
    key { tab = true }
  end
end)

check("no key makes the whole screen blink", function()
  start()
  maxBlink = 0
  for c in ("1q2w3e4r5tdslkpo;.,/? "):gmatch(".") do key(c); run(200) end
  for _ = 1, 9 do key { tab = true }; run(2500); key { down = true }; key { right = true } end
  assert(maxBlink < 6000, maxBlink .. " of 32400 pixels") -- pages in strips: text that stays is drawn again
end)

check("only the changes are sent, and nothing is left over", function()
  start()
  local seed = 7
  for k = 1, 90 do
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
  assert(shows "page 4 of 10" and shows "How loud the router is")
  key { tab = true }
  assert(shows "NEARBY")
  for n, title in ipairs { "SWEEP", "POWER", "NETWORKS", "WALK", "RAW" } do
    key { tab = true }; run(4100)
    assert(shows(title), title)
    key "?"
    assert(shows("page " .. n + 4 .. " of 10") and shows(title), title)
    key { tab = true }
  end
  key { tab = true }
  assert(shows "CHEAT SHEET" and shows "page 1 of 10")
  key { tab = true }
  assert(shows "BANDWIDTH")
  key "?"
  assert(shows "page 3 of 10")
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
  assert(commas(head) == 51 and commas(one) == 51 and commas(two) == 51, commas(head) .. " " .. commas(one) .. " " .. commas(two))
  assert(one:find("mark", 1, true) and two:find("auto", 1, true))
  noCard = true
  key { enter = true }
  assert(rows == 2 and shows "SD card error")
end)

local function open(title)
  for _ = 1, 8 do run(4100); if shows(title, 38, 1) then return end key { tab = true } end
  error("no page " .. title)
end
local function lines(why) return select(2, (files["log_b1.csv"] or ""):gsub("," .. why .. ",", "")) end

check("SWEEP finds the lowest power that works, and puts the power back", function()
  start()
  key "q"; key "d" -- 18 dBm, and the load, which has to wait
  open "SWEEP"
  local seen, loads = {}, 0
  pingMs = function() seen[#seen + 1] = radio.tx return (radio.tx >= 11 or pings % 5 > 0) and 5 or nil end
  dl = function(most)
    loads = loads + 1
    now = now + 700
    if radio.tx < 8 then return nil, "request failed" end
    return { status = 200, bytes = most, head_ms = 500, body_ms = 200 }
  end
  key " "
  assert(busy)
  loads = 0
  key { enter = true }; key "l"; key { down = true }; key "?" -- not now
  assert(busy and not s.limit)
  run(60000)
  assert(not busy and #sweep == 9, #sweep) -- 20 to 7, where the download fails
  assert(shows "11 dBm" and radio.tx == 18 and s.tx == 10, radio.tx)
  assert(seen[1] == 20 and #seen == 180 and lines "sweep" == 9 and lines "mark" == 0)
  key "?"; key { tab = true }
  assert(shows "11 dBm") -- still there
  key " "; run(2000); key { tab = true } -- leaving ends it
  assert(not busy and radio.tx == 18)
  open "SWEEP"
  pingMs = function() end
  key " "; run(30000)
  assert(not busy and #sweep == 1 and shows "Nothing worked" and radio.tx == 18)
end)

check("SWEEP goes by the pings alone when there is no download at all", function()
  start()
  dl = function() return nil, "request failed" end
  pingMs = function() return (radio.tx > 5 or pings % 3 > 0) and 5 or nil end
  open "SWEEP"
  key " "; run(3000)
  assert(busy and shows "Pings only: request failed")
  run(60000)
  assert(not busy and #sweep == 11 and shows "BY PING ALONE 7 dBm (request failed)", #sweep)
  dl = nil
  key " "; run(1000); key " "
  pingMs = function() end
  key " "; run(20000)
  assert(#sweep == 1 and shows "Nothing worked")
end)

-- The battery on POWER: what each thing costs, on top of its own fall and jumps.
local function costs()
  local seed, before = 1, 0
  battery = function()
    seed = seed * 1103515245 + 12345 & 0x7fffffff
    local mv = 4000 - now / 20000 + (seed >> 8) % 31 - 15
    if radio.on then mv = mv - 9 - (radio.ps == "none" and 12 or radio.ps == "min" and 3 or 0) end
    if pings > before then mv, before = mv - radio.tx, pings end
    return math.floor(mv + 0.5)
  end
end
local function lit() return hw.light and hw.panel and hw.motion and hw.mhz == 240 end
local function allOff() return not (hw.light or hw.panel or hw.motion or hw.lora) and hw.mhz == 80 end

check("POWER runs every test several times in the dark, and averages them", function()
  start()
  costs()
  key "2"; key "e"; key "q"; run(2000) -- save max, 1 in 2, 18 dBm
  open "POWER"
  key { left = true }
  assert(shows "Runs all five 3 times, about 15 min.")
  key " "
  assert(busy and lit() and shows "Going dark")
  run(3100)
  assert(allOff() and dark)
  local seen, was = 0, now
  local rect, write = screen.rect, screen.text
  screen.rect = function(...) if not hw.light then seen = seen + 1 end return rect(...) end
  screen.text = function(...) if not hw.light then seen = seen + 1 end return write(...) end
  while busy and now - was < 1200000 do run(1000); assert(not busy or allOff(), "something came on") end
  assert(not busy and seen == 0, seen .. " drawn in the dark")
  assert((now - was) / 60000 < 15, "took " .. (now - was) / 60000)
  run(5000)
  assert(lit() and radio.on and radio.ps == "max" and radio.li == 2 and radio.tx == 18)
  for n, want in ipairs { 9, 3, 18, 18, 9 } do
    assert(#results[n] == 3, n .. ": " .. #results[n])
    for k, mv in ipairs(results[n]) do assert(math.abs(mv - want) < 3, n .. "." .. k .. ": " .. mv) end
  end
  assert(lines "power_test" == 15 and lines "power_avg" == 5 and lines "auto" == 0)
  -- Each try is a row of its own, and the average is that of its tries.
  local sum, avg, fields = 0, nil, nil
  for row in files["log_b1.csv"]:gmatch("[^\n]+") do
    local f = {}
    for v in (row .. ","):gmatch("([^,]*),") do f[#f + 1] = v end
    fields = fields or #f
    assert(#f == fields, row)
    if f[4] == "power_test" and f[fields - 5] == "tx_20_2" then
      sum = sum + tonumber(f[fields - 4])
      assert(f[fields - 2] == "1" and f[fields] == "")
    elseif f[4] == "power_avg" and f[fields - 5] == "tx_20_2" then
      avg = tonumber(f[fields - 4])
      assert(f[fields - 1] == "" and f[fields] == "3")
    end
  end
  assert(math.abs(sum / 3 - avg) < 0.02, sum / 3 .. " " .. avg)
  key { down = true }; key { down = true }
  assert(shows "3 tries: it costs more")
  battery = nil; run(2000)
  whole "results"
end)

check("any key stops POWER, and puts everything back, also a radio that is off", function()
  for ms = 300, 90000, 5300 do
    for n, k in ipairs { " ", "x", { tab = true }, { delete = true } } do
      start()
      key "w"; key "q"; key "e"; run(2500)
      open "POWER"
      key " "; run(ms + n * 700)
      if ms > 60000 then run(170000) end -- well into the first round, where RADIO is
      assert(busy)
      key(k)
      assert(not busy and lit() and not dark, ms)
      run(6000)
      assert(radio.on and radio.ps == "none" and radio.tx == 18 and radio.li == 2, ms .. ": " .. tostring(radio.ps))
      assert(shows "POWER") -- the key did nothing else
    end
  end
end)

check("POWER finishes also far from the router, where the link keeps breaking", function()
  for _, every in ipairs { 25000, 40000, 100000 } do
    start()
    costs()
    open "POWER"
    key { left = true }; key " "; run(20000)
    local was, breaks = now, now + every
    while busy and now - was < 3600000 do
      run(1000)
      if now >= breaks then radio.joinAt, breaks = now + 5000, now + every end
    end
    assert(not busy and not results.early, every)
    for n, want in ipairs { 9, 3, 18, 18, 12 } do
      assert(#results[n] == 3 and results[n].lost == 0, every .. ": " .. n .. " has " .. #results[n])
      for _, mv in ipairs(results[n]) do assert(math.abs(mv - want) < 3, every .. ": " .. n .. " " .. mv) end
    end
    assert(lines "power_test" == 15 and lines "power_avg" == 5 and lines "power_end" == 1)
  end
end)

check("POWER leaves out only what can't hold the link, and says so", function()
  start()
  costs()
  open "POWER"
  key { left = true }; key " "; run(20000)
  local was = now
  while busy and now - was < 3600000 do
    run(1000)
    if radio.tx == 2 then radio.joinAt = now + 3000 end -- too quiet here
  end
  assert(not busy and #results[3] == 0 and results[3].lost == 3)
  for _, n in ipairs { 1, 2, 4, 5 } do assert(#results[n] == 3, n) end
  assert(lines "power_avg" == 4 and lines "power_lost" == 3 and lit() and radio.tx == 20)
  key { down = true }; key { down = true }
  assert(shows "link lost" and shows "The link broke too often")
end)

check("POWER waits for a network that is gone, restarts the radio, and gives up after 5 minutes", function()
  start()
  costs()
  open "POWER"
  key { left = true }; key " "; run(30000)
  radio.joinAt = now + 1000000000
  run(30000)
  local was = radio
  run(20000)
  assert(busy and radio ~= was) -- a new start, and this one joins
  run(150000)
  assert(busy and #results[1] == 1, "goes on")
  local gone = now
  while busy and now - gone < 900000 do run(1000); radio.joinAt = now + 100000 end
  assert(not busy and now - gone > 290000 and now - gone < 400000, now - gone)
  assert(lit() and radio.ps == "min" and shows "Early: the link was gone")
  assert(files["log_b1.csv"]:find(",power_end,.-,link,"))
  radio.joinAt = now + 1000000; run(2000)
  key " "
  assert(not busy)
  open "SWEEP"; key " "
  assert(not busy)
end)

check("NETWORKS lists all, and finds the emptiest channel", function()
  start()
  open "NETWORKS"
  run(3000)
  assert(#nets == 5 and shows "fifth" and shows "BEST: 1")
  local list = {}
  for k = 1, 16 do list[k] = { ssid = k == 1 and "home" or "n" .. k, rssi = -40 - k * 3, channel = k == 1 and 11 or k % 6 + 1 } end
  nets = list
  key { down = true }
  assert(netAt == 2 and shows "BEST: 11") -- the only one there is mine
  for _ = 1, 8 do key { down = true } end
  assert(netAt == 10 and shows "n10")
  key { up = true }; whole "networks"
  nets = {}
  key { down = true }
  assert(shows "No networks found")
end)

check("WALK fills its chart, goes around, and marks", function()
  start()
  open "WALK"
  key "z"
  for k = 1, 230 do
    radio.rssi = -40 - k % 60
    maxBlink = 0
    run(1000)
    assert(maxBlink < 1500, k .. ": " .. maxBlink) -- a mark may leave, the rest stays
    if k % 20 == 0 then key " " end
  end
  assert(#walk.marks == 6 and walk.n >= 220 and walk.hi == -40 and walk.lo == -99, walk.n)
  local n = 0
  for k in pairs(walk) do if math.type(k) == "integer" then n = n + 1 end end
  assert(n == 104, n)
  whole "walk"
  local was = #tones
  key "k"; key "z"; run(3000)
  assert(#walk.marks == 0 and walk.n <= 5 and #tones <= was + 1)
  radio.on = false; run(2500)
  assert(shows "radio off")
end)

check("RAW shows what there is, also with the radio off", function()
  start()
  open "RAW"; run(4100)
  for _, str in ipairs { "80 x 0.25", "3 beacons", "87 KB free" } do assert(shows(str), str) end
  radio.on = false; run(2100)
  assert(shows "TX SET" and not shows "80 x 0.25")
end)

check("HELP changes no setting but the reset", function()
  start()
  for _ = 1, 7 do key { tab = true } end
  calls = {}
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
