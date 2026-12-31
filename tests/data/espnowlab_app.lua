-- Runs the real ESP-NOW Lab (apps/espnowlab) against the real program of the yellow display
-- (companions/yellow_display/src/node.h) on a made-up air, for tests/test_espnowlab_app.py.
-- Prints one line for each check: its name and "ok" or what went wrong.
-- Usage: espnow_air espnowlab_app.lua <app folder>

local APP = arg[1]
local W, H = 240, 135
local files, down, tones, noCard, covered, power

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

local function start(displays)
  air.reset()
  down, tones, files, noCard, covered = {}, {}, {}, false, false
  px, before, blinked = {}, {}, {}
  for at = 0, W * H - 1 do px[at] = 0 end
  for _ = 1, displays or 1 do air.node() end
  package.path = APP .. "/?.lua"
  local function none() error("ESP-NOW Lab draws with text and filled boxes only") end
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
  sys = { millis = air.millis, sleep = air.step, boot = 1, app_dir = APP, heap = function() return 78000, 31732 end,
    battery_mv = function() return 4000 - air.millis() // 60000 end }
  sound = { tone = function(f) tones[#tones + 1] = f end }
  keys = { down = function(k) return down[k] or false end }
  storage = { exists = function(n) return files[n] ~= nil end,
    write = function(n, t) if noCard then return false end files[n] = t return true end,
    append = function(n, t) if noCard then return false end files[n] = files[n] .. t return true end }
  wifi = { tx_power = function(v) assert(v >= 2 and v <= 20, v) power = v return v end }
  dofile(APP .. "/main.lua")
  on_start()
end

local maxBlink = 0
local function run(ms)
  for _ = 1, math.max(1, ms // 33) do
    air.step(33)
    before, blinked = {}, {}
    on_frame(33)
    local n = 0
    for at in pairs(blinked) do if px[at] == before[at] then n = n + 1 end end
    maxBlink = math.max(maxBlink, n)
  end
end
local function key(k) on_key(type(k) == "table" and k or { char = k }); run(66) end
local function hold(c, ms) down[c] = true; on_key { char = c }; run(ms); down[c] = nil; run(66) end
local TAB, ENTER = { tab = true }, { enter = true }
local function write(str) for c in str:gmatch(".") do key(c) end end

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
  redraw()
  on_frame(33)
  local was = {}
  for at = 0, W * H - 1 do was[at] = px[at]; px[at] = 0xF81F end
  covered = true
  redraw()
  on_frame(33)
  for at = 0, W * H - 1 do
    assert(was[at] == px[at], what .. ": pixel " .. at % W .. "," .. at // W .. " is left over")
  end
end

local function check(name, fn)
  local ok, err = pcall(fn)
  print(name .. "|" .. (ok and "ok" or tostring(err)))
end


local function open(title)
  for _ = 1, 8 do run(4100); if shows(title, 50, 1) then return end key(TAB) end
  error("no page " .. title)
end
local function lines_of(why) return select(2, (files["log_b1.csv"] or ""):gsub("," .. why .. ",", "")) end
local function found(channel)
  run(12000)
  assert(linked(peer()), "not found")
  local i = air.info(peerAt)
  assert(i.linked and i.channel == (channel or s.channel), "it is on " .. i.channel)
end

check("the display finds the Cardputer on every channel, also when a neighbor channel can be heard", function()
  for ch = 1, 11 do
    start(0)
    s.channel = ch
    assert(espnow.channel(ch))
    air.node(); air.set(1, { leak = 60 })
    local from = air.millis()
    while not (peer() and linked(peer())) and air.millis() - from < 12000 do run(33) end
    assert(air.millis() - from < 9000, ch .. ": " .. air.millis() - from .. " ms")
    run(2000)
    assert(air.info(1).channel == ch, ch .. ": it stays on " .. air.info(1).channel)
  end
end)

check("without a display the app says so, and no test starts", function()
  start(0)
  run(3000)
  assert(shows "Looking for the yellow display")
  key "p"; assert(not testRuns() and shows "nobody answers")
  key "g"; key " "; key "n"
  open "SWEEP"; key " "
  assert(not busy)
  open "WALK"; run(3000)
  assert(shows "looking..." and walk.n == 0)
end)

check("pings and the speed test count right on a good link", function()
  start(); found()
  key "p"; run(5000)
  assert(ping.count == 50 and ping.lost == 0 and ping.avg > 4 and ping.avg < 8, ping.avg)
  key "g"; run(3000)
  assert(speed.lost == 0 and speed.sent > 200, speed.sent)
  assert(speed.kbps > 60 and speed.kbps < 122, speed.kbps) -- 1 Mbit/s is 122 KB/s
  assert(speed.count == air.info(1).burst)
  hold("2", 3000)
  assert(RATES[s.rate] == "65n" and not speed and not ping)
  key "g"; run(3000)
  assert(speed.kbps > 500, speed.kbps)
  assert(lines_of "ping" == 1 and lines_of "speed" == 2)
end)

check("ANSWERS off shows what the retries hide", function()
  start(); found()
  air.set(1, { loss = 30 })
  key "p"; run(9000)
  assert(ping.lost <= 1, ping.lost)
  key "t"; key "p"; run(16000)
  assert(ping.lost > 12 and ping.lost < 38, ping.lost) -- 30 % each way: about half
  key "g"; run(3000)
  local part = speed.lost / speed.sent
  assert(part > 0.2 and part < 0.4, part)
end)

check("every size and speed works, and a size the display can't take is refused", function()
  start(); found()
  hold("3", 3000)
  assert(SIZES[s.size] == 1470)
  for _ = 1, #RATES do
    key "p"; run(6000)
    assert(ping.lost == 0, RATES[s.rate])
    key "2"
  end
  start(); air.set(1, { max = 250 }); found()
  hold("3", 3000)
  assert(SIZES[s.size] == 250 and shows "the other end takes 250")
end)

check("a new channel takes the display along, and so does Del", function()
  start(); found()
  key "4"; run(700)
  assert(s.channel == 2 and air.info(1).channel == 2, air.info(1).channel)
  for _ = 1, 9 do key "4" end
  run(700)
  assert(s.channel == 11 and air.info(1).channel == 11)
  local n = #tones
  key "4"
  assert(s.channel == 11 and tones[#tones] == 160 and #tones > n)
  key "q"; key "w"; key "2"; key "e"; key "t"; key "k"
  assert(power == 18 and not beeps)
  key { backspace = true }; run(700)
  assert(s.channel == 1 and air.info(1).channel == 1 and power == 20 and beeps and linked(peer()))
  for k, v in pairs(D) do assert(s[k] == v, k) end
end)

check("the channel changes also while nobody hears it, and the display finds it", function()
  start(); found()
  air.set(1, { loss = 100 }); key "4"; key "4"; key "4"; run(1000)
  assert(air.info(1).channel == 1)
  air.set(1, { loss = 0 }); run(25000)
  assert(linked(peer()) and air.info(1).channel == 4 and s.channel == 4)
end)

check("out of reach and back", function()
  start(); found()
  air.set(1, { loss = 100 }); run(5000)
  assert(not linked(peer()) and shows "No answer any more")
  run(30000)
  air.set(1, { loss = 0 }); run(9000)
  assert(linked(peer()) and shows "HEARS YOU" and #peers == 1)
end)

check("a test ends when the display goes away in the middle", function()
  for _, k in ipairs { "p", "g" } do
    start(); found()
    key(k); run(400)
    assert(testRuns())
    air.set(1, { on = false }); run(20000)
    assert(not testRuns() and (k == "g" and not speed or k == "p" and ping.lost > 10))
  end
  start(); found()
  open "SWEEP"; key " "; run(3000)
  air.set(1, { on = false }); run(80000)
  assert(not busy and #sweep == 10 and not sweep[10][3])
end)

check("two displays: n goes to the other one, and only its answers count", function()
  start(2); run(12000)
  assert(#peers == 2 and peers[1].name ~= peers[2].name)
  key "t"; key "p"; run(6000) -- to everyone: both answer
  assert(ping.count == 50 and ping.lost == 0, ping.lost)
  key "t"
  local was = { air.info(1).pings, air.info(2).pings }
  key "p"; run(6000)
  local a, b = air.info(1).pings - was[1], air.info(2).pings - was[2]
  assert(a + b == 50 and a * b == 0)
  local one = peer().name
  key "n"
  assert(peer().name ~= one and shows("now with " .. peer().name) and not ping)
  was = { air.info(1).pings, air.info(2).pings }
  key "p"; run(6000)
  assert((air.info(1).pings - was[1]) * a == 0 and (air.info(2).pings - was[2]) * b == 0)
end)

check("SWEEP tries every speed, and puts the rate back", function()
  start(); found()
  key "2"; key "2"
  open "SWEEP"
  key " "; run(300)
  key "1"; key(ENTER); key "?"; key { down = true }
  assert(busy and shows "SWEEP", 1)
  run(30000)
  assert(not busy and #sweep == 10 and s.rate == 3 and lines_of "sweep" == 10)
  assert(shows "Best here: 65 Mbit/s")
  key " "; run(1000); key " "
  assert(not busy and s.rate == 3)
  key " "; run(1000); key(TAB)
  assert(not busy and not testRuns() and s.rate == 3)
end)

check("WALK fills its chart, goes around, marks, and shows losses", function()
  start(); found()
  open "WALK"
  key "z"
  for k = 1, 230 do
    air.set(1, { rssi = -40 - k % 60, loss = k % 7 == 0 and 97 or 0 })
    maxBlink = 0
    run(1000)
    assert(maxBlink < 1600, k .. ": " .. maxBlink)
    if k % 20 == 1 then key " " end
    if k % 50 == 0 then whole("walk " .. k) end
  end
  assert(#walk.marks == 6 and walk.n > 200 and walk.lost > 20 and walk.hi == -40, walk.hi)
  local n = 0
  for k in pairs(walk) do if math.type(k) == "integer" then n = n + 1 end end
  assert(n == 104, n)
  key "z"; run(2500)
  assert(#walk.marks == 0 and walk.n <= 4)
  key(TAB); run(300)
  assert(not testRuns(true)) -- its pings end with it
  open "WALK"
  for _ = 1, 8 do key "q"; run(100) end -- they are in nobody's way
  assert(TXS[s.tx] == 7, TXS[s.tx])
  key "p"; run(5000)
  assert(ping and ping.count == 50 and walk.n > 1)
end)

check("TALK: texts arrive once, also on a bad link, and the button answers", function()
  start(); found()
  open "TALK"
  write "kp?g 12"
  assert(typed == "kp?g 12" and beeps and not testRuns() and shows "kp?g 12")
  key { backspace = true }; write "3!"
  key(ENTER); run(1500)
  assert(air.info(1).text == "kp?g 13!" and air.info(1).texts == 1 and typed == "" and lines[1].state == "ok")
  air.set(1, { loss = 75 })
  for k = 1, 6 do write("n" .. k); key(ENTER); run(4000) end
  local ok = 0
  for _, l in ipairs(lines) do if l.state == "ok" then ok = ok + 1 end assert(l.state) end
  assert(air.info(1).texts >= ok and air.info(1).texts <= 7, air.info(1).texts)
  air.set(1, { loss = 0 })
  air.press(1); run(500)
  assert(shows "pressed its button (1)" and peer().presses == 1)
  write(("x"):rep(50))
  assert(#typed == 36 and tones[#tones] == 160)
  whole "talk"
  air.set(1, { on = false }); run(5000)
  key(ENTER)
  assert(#typed == 36 and shows "nobody answers") -- nothing typed is lost
  key(TAB)
  assert(shows "RAW")
end)

check("an app that starts again is not taken for the old one", function()
  start(); found()
  key "g"; run(3000)
  local sent = speed.sent
  open "TALK"; write "one"; key(ENTER); run(1000)
  espnow.stop(); on_exit()
  dofile(APP .. "/main.lua"); on_start(); found()
  key "g"; run(3000)
  assert(speed and speed.lost == 0 and speed.sent > sent / 2)
  open "TALK"; write "two"; key(ENTER); run(1000)
  assert(air.info(1).text == "two" and air.info(1).texts == 2)
end)

check("other senders are counted, and can't break anything", function()
  start(); found()
  local seed = 3
  local function byte() seed = seed * 1103515245 + 12345 & 0x7fffffff return seed >> 8 & 255 end
  for k = 1, 400 do
    local d = {}
    for n = 1, 1 + byte() % 40 do d[n] = string.char(byte()) end
    local str = table.concat(d)
    if k % 2 == 0 then str = "EL\1" .. ("hpgrKHPBRTx"):sub(k // 2 % 11 + 1, k // 2 % 11 + 1) .. str end
    air.stranger(str)
    if k % 9 == 0 then run(33) end
    if k == 100 then key "p" elseif k == 200 then key "g" end
  end
  run(3000)
  assert(others > 150 and #peers <= 8, others)
  open "RAW"
  assert(shows "not ours" and shows "ESP-NOW 2" and shows "76 KB free")
end)

check("nothing blinks while the app is left alone, on any page", function()
  start(); found()
  for n = 1, 7 do
    run(4100)
    maxBlink = 0
    for k = 1, 8 do air.set(1, { rssi = -50 - k * 5 }); run(1000) end
    assert(maxBlink < 400, "page " .. n .. ": " .. maxBlink .. " pixels go dark and come back in one frame")
    key(TAB)
  end
end)

check("only the changes are sent, and nothing is left over", function()
  start(); found()
  local seed = 7
  for k = 1, 90 do
    seed = seed * 1103515245 + 12345 & 0x7fffffff
    local at = (seed >> 8) % 26 + 1
    if at >= 25 then key(TAB) else key(("1q2w3e4rtnk pog;.,/;?z.,"):sub(at, at)) end
    if k % 3 == 0 and not testRuns() then whole("after " .. k .. " keys") end
  end
end)

check("Tab goes through the pages, ? opens the page's help and Tab goes back", function()
  start(); found()
  for n, title in ipairs { "SET", "LINK", "SWEEP", "WALK" } do
    run(4100)
    assert(shows(title, 50, 1), title)
    key "?"
    assert(shows("page " .. n + 2 .. " of 9") and shows(title, 32, 1), title)
    key(TAB); key(TAB)
  end
  run(4100)
  assert(shows("TALK", 50, 1))
  key(TAB); key(TAB)
  assert(shows "CHEAT SHEET" and shows "page 1 of 9")
  local was = power
  for c in ("1q2w3e4rtnpgk"):gmatch(".") do key(c) end
  assert(power == was and not testRuns() and beeps)
  for _ = 1, 9 do for _ = 1, 11 do key { down = true } end key { right = true } end
  key(TAB)
  assert(shows "TX POWER")
end)

check("log rows have every column and no address, also on a card that fails", function()
  start(); found()
  key "p"; run(5000); key "g"; run(3000)
  key(ENTER)
  open "TALK"; write "secret"; key(ENTER)
  run(61000)
  local text, columns = files["log_b1.csv"], nil
  for row in text:gmatch("[^\n]+") do
    local n = select(2, row:gsub(",", ""))
    columns = columns or n
    assert(n == columns, row)
  end
  assert(columns == 33 and lines_of "mark" == 1 and lines_of "auto" >= 1, columns)
  assert(not text:find("3A", 1, true) and not text:find(":%x%x:") and not text:find("secret"))
  noCard = true
  open "SET"; key(ENTER)
  assert(shows "SD card error")
end)

check("everything fits its place in every state", function()
  start(); found()
  local P = dofile(APP .. "/page_set.lua")
  local function fits(what)
    for _, label, name, note in ITEMS:gmatch(ITEM) do
      local value, _, own = P.shown(name)
      assert(#label <= 8 and #value <= 10, what .. name .. ": " .. value)
      assert(#(own or note) <= 16, what .. name .. ": " .. (own or note))
    end
  end
  fits "start "
  local p = peer()
  p.rssi, p.theirs, p.noise, p.theirNoise = -101, -102, -99, -99
  s.rate, s.size, s.tx, s.acks, s.channel = 3, 7, 4, false, 11
  ping, speed = { avg = 249.96, min = 200.5, max = 249.9, jitter = 149.5, lost = 49, count = 50, loss = 98 },
    { kbps = 1234.5, sent = 4999, lost = 4999, count = 0, loss = 100 }
  fits "worst "
  for _ = 1, 7 do on_key { char = "~" }; on_frame(33); on_key(TAB); on_frame(33) end
end)

check("a radio that doesn't start is said, and the app doesn't crash", function()
  air.refuse "not enough memory"
  local real, said = nil, ""
  local reset = air.reset
  air.reset = function() reset() air.refuse "not enough memory" end
  local ok, e = pcall(function()
    start()
  end)
  air.reset = reset
  assert(not ok and e:find("filled boxes only"), e) -- it writes on a cleared screen, without paint.lua
end)
