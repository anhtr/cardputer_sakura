-- Runs apps/meshcore (all of it, with a stand-in radio, screen and card) for
-- tests/test_meshcore_app.py. What it sends and understands is compared with packets that
-- MeshCore's own code made (meshcore_vectors.lua): byte for byte where MeshCore leaves
-- no choice. Prints "name|ok" or "name|what went wrong" for each check.

local APP, HERE, TOOLS = arg[1], arg[0]:match("^(.*/)"), arg[2]
local sim = dofile(TOOLS .. "/sim_crypto.lua")
local V = dofile(HERE .. "meshcore_vectors.lua")
local function unhex(s) return (s:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end)) end
for k, v in pairs(V) do if type(v) == "string" then V[k] = unhex(v) end end
local realopen = io.open
package.path = APP .. "/?.lua"

local T, CLOCK, files, sent, air, tones, noSwitch, noRadio, cardFull
local radio, set
local signatures = {} -- made by MeshCore: what was signed -> the signature
for _, a in ipairs { V.advert, V.bob_advert } do
  signatures[a:sub(3, 34) .. a:sub(3, 38) .. a:sub(103)] = a:sub(39, 102)
end
local identity

local function reset()
  T, CLOCK, files, sent, air, tones = 1000, V.advert_time, {}, {}, {}, 0
  noSwitch, noRadio, cardFull, identity = false, false, false, V.me
  radio = { mode = "off", sent = 0, send_errors = 0, preambles = 0, headers = 0, packets = 0 }
  set = {}
end

local function file_api(dir)
  return { read = function(n) return files[dir .. n] end, exists = function(n) return files[dir .. n] ~= nil end,
    write = function(n, d) if cardFull then return false end files[dir .. n] = d; return true end,
    append = function(n, d) if cardFull then return false end files[dir .. n] = (files[dir .. n] or "") .. d; return true end }
end
storage, private = file_api("synced/"), file_api("private/")
io.open = function(path, mode)
  if path:sub(1, 8) ~= "private/" then return realopen(path, mode) end
  local d, at = files[path], 0
  if not d then return nil end
  return { read = function() local r = d:sub(at + 1); at = #d; return r end, close = function() end,
    seek = function(_, from, n) at = from == "end" and #d or n; return at end }
end
sys = { millis = function() return T end, boot = 7, version = 261230001, app_dir = APP, private_dir = "private",
  battery_mv = function() return 3900 end, heap = function() return 70000, 40000 end,
  utc = function() return CLOCK and "2026-12-30T18:06:41Z" end }
os = { time = function() return CLOCK or T // 1000 end, clock = os.clock }
sound = { tone = function() tones = tones + 1 end }
keys = { down = function() return false end }
local drawn, tooWide
screen = setmetatable({ WHITE = 1, BLACK = 0, NAVY = 2, rgb = function() return 3 end,
  text = function(x, _, s, _, scale)
    assert(math.type(x) == "integer")
    drawn[#drawn + 1] = s
    if x < 0 or x + #s * 6 * scale > 241 then tooWide = s end
  end,
  clear = function() drawn = {} end }, { __index = function() return function() return true end end })
drawn = {}
crypto = { sha256 = sim.sha256, hmac = sim.hmac, aes = sim.aes,
  random = function(n) return ("\7"):rep(n) end,
  identity = function() return identity end,
  new_identity = function() identity = V.me; return identity end,
  sign = function(d) return assert(signatures[identity .. d], "signs something MeshCore wouldn't") end,
  verify = function(k, d, s) return signatures[k .. d] == s end,
  shared = function(k) return k == V.bob and V.shared or sim.shared_by(identity, k) end }
lora = {
  start = function() if noRadio then return nil, "no lora module" end radio.mode = "standby"; return true end,
  set = function(n, v) set[n] = v; return true end,
  receive = function() radio.mode = "rx"; return true end,
  arm = function(on, no) if on and noSwitch and not no then return nil, "no antenna switch" end radio.armed = on; return true end,
  airtime = function(n) return 100 + 4 * n end,
  status = function()
    if radio.mode == "tx" and T >= radio.till then radio.mode, radio.sent = "rx", radio.sent + 1 end
    return radio
  end,
  send = function(d)
    assert(radio.armed, "sends without a yes")
    if radio.mode == "tx" then return nil, "sending" end
    sent[#sent + 1], radio.mode, radio.till = d, "tx", T + 100 + 4 * #d
    return 100 + 4 * #d
  end,
  packet = function()
    local d = table.remove(air, 1)
    if d then return d, { rssi = -101.5, snr = 4.25, crc_ok = true } end
  end }

local function run(ms) for _ = 1, (ms or 33) // 33 do T = T + 33; on_frame(33) end end
local function key(k) on_key(type(k) == "table" and k or { char = k }); run(66) end
local function type_(s) for c in s:gmatch(".") do on_key { char = c } end run(66) end
local function hear(raw) air[#air + 1] = raw; run(66) end
local ENTER, TAB, BACK = { enter = true }, { tab = true }, { backspace = true }
local function shows(s) return table.concat(drawn, "\n"):find(s, 1, true) ~= nil end

local function start(yes)
  for _, n in ipairs { "mesh", "store", "log" } do package.loaded[n] = nil end
  dofile(APP .. "/main.lua")
  mesh.name = "Cardputer"
  files["private/me.txt"] = files["private/me.txt"] or "Cardputer\n0\n1\n"
  on_start()
  run(66)
  key(yes and "y" or "n")
end

local function check(name, f)
  reset()
  local ok, err = xpcall(f, debug.traceback)
  print(name .. "|" .. (ok and "ok" or tostring(err):gsub("[\r\n]+", " / ")))
end
local function same(a, b, what)
  if a ~= b then
    local function hex(v) return type(v) == "string" and v:find("[^ -~]") and v:gsub(".", function(c) return ("%02x"):format(c:byte()) end) or tostring(v) end
    error((what or "value") .. ": got " .. hex(a) .. ", wanted " .. hex(b), 2)
  end
end

-- What we send is what MeshCore sends.

check("radio settings", function()
  start(true)
  for k, v in pairs { freq = 910.525, bw = 62.5, sf = 7, cr = 5, sync = 0x12, preamble = 32, crc = true, power = -7 } do same(set[k], v, k) end
end)

check("advert as MeshCore's", function()
  start(true)
  key(TAB)
  key("a")
  run(400)
  same(sent[1], V.advert)
end)

check("public text as MeshCore's", function()
  start(true)
  CLOCK = V.public_time
  type_("Hello, mesh")
  key(ENTER)
  run(400)
  same(sent[1], V.public)
end)

local function knowBob() hear(V.bob_advert); return assert(mesh.find(V.bob), "Bob not added") end

check("private text as MeshCore's", function()
  start(true)
  local bob = knowBob()
  CLOCK = V.private_time
  openChat(bob)
  type_("Are you there?")
  key(ENTER)
  run(400)
  same(sent[1], V.private)
  run(1000)
  same(chat.list[1].state, "sent")
  hear(V.bob_receipt)
  same(chat.list[1].state, "delivered")
  same(bob.plen, 0, "the way to Bob")
  run(1000)
  same(sent[2]:byte(1), 8 << 2 | 2, "the way back, sent straight to Bob")
  same(#sent, 2)
end)

-- What MeshCore sends is understood.

check("advert from MeshCore", function()
  start(false)
  local bob = knowBob()
  same(bob.name, "Bob"); same(bob.type, mesh.CHAT); same(bob.hops, 0)
  hear(V.bob_advert:sub(1, 60) .. "x" .. V.bob_advert:sub(62)) -- damaged, or forged
  same(#mesh.people, 1)
end)

check("public texts from MeshCore", function()
  start(false)
  hear(V.bob_public)
  hear(V.bob_public) -- again, from a repeater
  hear(V.bob_public_1hop)
  local l = publicChat.list
  same(#l, 2)
  same(l[1].name, "Bob"); same(l[1].text, "Hi there: it's Bob"); same(l[2].text, "from far")
  same(#sent, 0, "packets sent")
end)

check("private texts from MeshCore", function()
  start(true)
  local bob = knowBob()
  hear(V.bob_private_direct)
  same(bob.unread, 1)
  run(1500)
  same(sent[1]:byte(1), 3 << 2 | 1, "a receipt, to everyone while the way is unknown")
  local ts = string.pack("<I4B", V.bob_private_time, 0)
  same(sent[1]:sub(3, 6), sim.sha256(ts .. "I am. You?" .. V.bob):sub(1, 4), "the receipt")
  hear(V.bob_private_flood)
  run(1500)
  same(bob.unread, 2)
  same(sent[2]:byte(1), 8 << 2 | 1, "the way with a receipt")
end)

-- Our own rules.

check("nothing is sent without a yes", function()
  start(false)
  knowBob()
  hear(V.bob_private_flood)
  run(3000)
  same(#sent, 0)
  key(TAB)
  key("a")
  assert(shows("Is the antenna on?"))
  key("n")
  run(3000)
  same(#sent, 0)
  key("a"); key("y")
  run(1000)
  same(#sent, 1)
end)

check("the old cap without a switch", function()
  noSwitch = true
  start(true)
  assert(shows("No antenna switch"))
  assert(not mesh.armed)
  key("y")
  assert(mesh.armed)
end)

check("no radio, then one", function()
  noRadio = true
  dofile(APP .. "/main.lua")
  on_start(); run(66)
  assert(shows("No LoRa radio"))
  noRadio = false
  key(ENTER)
  assert(shows("Is the antenna on?"))
end)

check("a repeater's copy shows as passed on", function()
  start(true)
  type_("test"); key(ENTER); run(1500)
  same(publicChat.list[1].state, "sent")
  hear(sent[1]:sub(1, 1) .. "\1\x42" .. sent[1]:sub(3))
  hear(sent[1]:sub(1, 1) .. "\1\x43" .. sent[1]:sub(3))
  same(publicChat.list[1].heard, 2)
  assert(shows("passed on x2"))
  same(#publicChat.list, 1)
end)

check("three tries, then no receipt; a late one counts", function()
  start(true)
  local bob = knowBob()
  bob.path, bob.plen = "\x42", 1
  openChat(bob)
  type_("hey"); key(ENTER)
  run(40000)
  same(#sent, 3)
  same(sent[1]:byte(1) & 3, 2, "the first along the known way")
  same(sent[3]:byte(1) & 3, 1, "the last to everyone")
  same(chat.list[1].state, "unanswered")
  local ts = chat.list[1].ts
  hear("\13\0" .. sim.sha256(string.pack("<I4B", ts, 1) .. "hey" .. V.me):sub(1, 4))
  same(chat.list[1].state, "delivered")
end)

check("waits while someone else sends", function()
  start(true)
  type_("test"); key(ENTER)
  same(#sent, 0, "sent at once")
  radio.preambles, radio.headers = 1, 1
  run(600)
  same(#sent, 0, "sent into a packet")
  radio.packets = 1
  run(300)
  same(#sent, 1)
end)

check("chats come back, and stay out of the synced folder", function()
  start(true)
  local bob = knowBob()
  hear(V.bob_public)
  hear(V.bob_private_direct)
  type_("a secret plan"); key(ENTER); run(1500)
  for _, d in ipairs(sent) do
    if d:byte(1) >> 2 & 15 == 5 then hear(d:sub(1, 1) .. "\1\x42" .. d:sub(3)) end -- a repeater's copy
  end
  run(700000)
  on_exit()
  for name, d in pairs(files) do
    if name:sub(1, 7) == "synced/" then
      for _, w in ipairs { "Bob", "secret", "You?", "there" } do assert(not d:find(w, 1, true), name .. " has " .. w) end
    end
  end
  assert(files["synced/log_b7.csv"]:find("exit"))
  start(false)
  same(#mesh.people, 1); same(mesh.people[1].pub, V.bob); same(mesh.people[1].unread, 1); assert(mesh.people[1].keep)
  same(#publicChat.list, 2); same(publicChat.list[2].text, "a secret plan"); same(publicChat.list[2].heard, 1)
  openChat(mesh.people[1])
  same(chat.list[1].text, "I am. You?")
end)

check("without a clock the time still goes up", function()
  CLOCK = nil
  files["private/me.txt"] = "Cardputer\n1800000000\n1\n"
  start(true)
  same(now() >= 1800000000, true)
  type_("a"); key(ENTER); type_("b"); key(ENTER)
  assert(publicChat.list[2].ts > publicChat.list[1].ts)
  files["private/me.txt"] = "Cardputer\n0\n1\n"
  start(false)
  same(now() // 86400, 1798588800 // 86400, "the day the firmware was built")
end)

check("a full card is said, not fatal", function()
  cardFull = true
  start(true)
  hear(V.bob_public)
  assert(shows("SD card error"))
  type_("x"); key(ENTER); run(800000); on_exit()
end)

check("long and odd texts", function()
  start(true)
  type_(("0123456789"):rep(20))
  same(#chat.draft, 160 - #"Cardputer: ")
  key(ENTER)
  run(2000)
  assert(#sent[1] <= 255)
  same(plain("caf\xC3\xA9 \xF0\x9F\x98\x80\xF0\x9F\x91\x8D\xF0\x9F\x8F\xBD \xE2\x80\x99 \xF0\x9F\x9A\x97 a\tb"), "caf\130 \2+1 ' \254 a b")
  same(plain("bad \xFF\xC3"), "bad \254\254")
  same(table.concat(wrap("aaa bbb ccc", 7), "|"), "aaa bbb|ccc")
  same(table.concat(wrap("aaaaaaaaaa", 4, 2), "|"), "aa|aaaa|aaaa")
  same(table.concat(wrap("", 4), "|"), "")
end)

check("a full list keeps those with chats", function()
  start(false)
  local bob = knowBob()
  bob.keep, bob.seen = true, 0
  for n = 1, 60 do
    local pub = sim.sha256("p" .. n)
    local ts, data = string.pack("<I4", 5), (n % 3 == 0 and "\x82" or "\x81") .. "P" .. n
    signatures[pub .. pub .. ts .. data] = ("s"):rep(64)
    CLOCK = CLOCK + 1
    hear("\17\0" .. pub .. ts .. ("s"):rep(64) .. data)
  end
  same(#mesh.people, 30)
  assert(mesh.find(V.bob), "Bob is gone")
  local repeaters = 0
  for _, p in ipairs(mesh.people) do if p.type == mesh.REPEATER then repeaters = repeaters + 1 end end
  assert(repeaters <= 1, "repeaters kept instead of people: " .. repeaters)
end)

check("garbage from the air", function()
  start(true)
  knowBob()
  math.randomseed(3)
  local good = { V.advert, V.bob_advert, V.bob_public, V.bob_private_direct, V.bob_private_flood, V.bob_receipt, V.public }
  for n = 1, 6000 do
    local d = good[n % #good + 1]
    local at = math.random(0, #d)
    d = d:sub(1, at) .. string.char(math.random(0, 255)) .. d:sub(at + math.random(1, 2), math.random(1, 3) == 1 and math.random(0, #d) or -1)
    if n % 5 == 0 then d = string.char(math.random(0, 63), math.random(0, 255)) .. d end
    mesh.receive(d)
    if n % 50 == 0 then run(66) end
  end
  -- And sealed by someone who has the key, with nonsense inside.
  for n = 1, 2000 do
    local d = ""
    for _ = 1, math.random(1, 60) do d = d .. string.char(math.random(0, 255)) end
    mesh.receive(string.char(5 << 2 | 1, 0) .. sim.sha256("\x8b\x33\x87\xe9\xc5\xcd\xea\x6a\xc9\xe5\xed\xba\xa1\x15\xcd\x72"):sub(1, 1)
      .. mesh.seal("\x8b\x33\x87\xe9\xc5\xcd\xea\x6a\xc9\xe5\xed\xba\xa1\x15\xcd\x72" .. ("\0"):rep(16), d))
    mesh.receive(string.char((n % 2 == 0 and 2 or 8) << 2 | 1 + n // 2 % 2, 0) .. V.me:sub(1, 1) .. V.bob:sub(1, 1) .. mesh.seal(V.shared, d))
    if n % 50 == 0 then run(66) end
  end
  run(5000)
end)

check("every page fits the screen", function()
  start(true)
  local bob = knowBob()
  bob.name = ("Wide name "):rep(3)
  hear(V.bob_public); hear(V.bob_private_direct)
  type_(("word "):rep(40)); key(ENTER)
  tooWide = nil
  for _, title in ipairs { "PUBLIC", "PEOPLE", "ME", "HELP", "PUBLIC", "PEOPLE" } do
    run(6000)
    assert(shows(title), "not on " .. title)
    if title == "PEOPLE" then
      key(ENTER); run(6000)
      assert(shows("private"))
      key(TAB)
    end
    if title ~= "HELP" then
      if #(chat.draft or "") > 0 then key { delete = true } end
      key("?"); run(100)
      assert(shows("HELP") and shows("page "), "no help for " .. title)
      key(TAB)
    end
    key(TAB)
  end
  same(tooWide, nil, "past the edge")
end)
