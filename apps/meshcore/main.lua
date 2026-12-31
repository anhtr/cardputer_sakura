-- MeshCore
-- version: 0.1
-- category: tools
-- Text messages over LoRa with people who use MeshCore (meshcore.io), without phone or
-- internet: the Public channel, a list of who was heard, and private messages with
-- receipts. Needs M5Stack's Cap LoRa-1262 and firmware 0.28 (ADR 0051).
--
-- Tab switches pages: PUBLIC (the channel everyone can read), PEOPLE (Enter opens a
-- private chat), ME (name, sending, sounds), HELP. In a chat every key types; Enter sends,
-- Fn + up/down scrolls, Fn + Backspace clears, and ? on an empty line opens the help.
-- Elsewhere: up/down pick, a says hello (tells the mesh our name and key), ? is help.
--
-- NEVER send without the antenna: it can damage the radio. The app asks at each start
-- and only listens until the answer is yes. The firmware sends only what the US allows
-- without a license (ADR 0038): at MeshCore's bandwidth that is -7 dBm, over 100 times
-- less power than most MeshCore devices use, so it hears much further than it reaches.
--
-- It passes on nothing for others (it is no repeater) and answers no requests.
-- Our secret key is in the device's flash. Messages and people are on the SD card in
-- /private_sakura, which is never synced. Only counts are logged: log_b<boot>.csv.
--
-- Memory: only the page on screen is loaded (page_*.lua, and store.lua, log.lua, help_* when
-- needed) and dropped again. What the files share is global here, and only here. A page
-- is a table: title, foot (its keys), draw(), key(k, c, arrow) (true: used), and
-- if it needs them enter() and leave(). mesh.lua is MeshCore itself, without a screen.

C = {
  white = screen.WHITE, black = screen.BLACK, navy = screen.NAVY,
  yellow = screen.rgb(255, 255, 0), red = screen.rgb(255, 64, 64), orange = screen.rgb(255, 165, 0),
  grey = screen.rgb(128, 128, 128), lgrey = screen.rgb(170, 170, 170), green = screen.rgb(64, 224, 96),
  darkred = screen.rgb(72, 16, 16), dim = screen.rgb(73, 73, 85), cyan = screen.rgb(0, 255, 255),
  pink = screen.rgb(255, 130, 200), blue = screen.rgb(110, 170, 255),
}

-- "USA/Canada (Recommended)" in MeshCore's own app, with its firmware's preamble at SF7.
RADIO = { freq = 910.525, bw = 62.5, sf = 7, cr = 5, sync = 0x12, preamble = 32, crc = true, boost = true, power = -7 }
local MOST = 30                    -- messages of a chat kept in memory
local HELLO_MS = 60000             -- between two hellos: each one travels the whole mesh
local LOG_EVERY_MS = 600000

mesh = require("mesh")
signal = nil                       -- how the last packet came in: rssi and snr
beeps = true
clockSet = false                   -- the time came from the internet, not from a guess
publicChat = { list = {}, draft = "", back = 0, unread = 0 }
chat = publicChat                  -- the open one; a private one has `who`
picked = nil                       -- the person on PEOPLE
helpAt, helpItem = 1, 1            -- HELP: what it shows

local ORDER = { "public", "people", "me", "help" }
local FILES = { public = "page_chat", people = "page_people", me = "page_me", help = "page_help", private = "page_chat" }
local page, P = "public", nil      -- its name, and its table
local backTo                       -- the page that ? was pressed on
local ask                          -- a question over the page: { "antenna" or "switch", what to do on a yes }
local why                          -- why there is no radio
local msg, msgColor, msgUntil = "", C.white, 0
local drawAt, logAt, savedAt, peopleAt, helloAt = 0, 0, 0, nil, nil
local base, baseAt = 0, 0          -- the guessed time, and when it was

-- sound and messages --------------------------------------------------------------

function beep(freq, ms) if beeps then sound.tone(freq, ms or 30) end end
function buzz() beep(160, 120) end
function redraw() drawAt = 0 end

-- Shows a message in the header for 5 s.
function say(str, color) msg, msgColor, msgUntil = str, color or C.white, sys.millis() + 5000; redraw() end

-- Runs a file of the app and drops it again.
local function load(name)
  local f = require(name)
  package.loaded[name] = nil
  return f
end

-- time ----------------------------------------------------------------------------

-- Unix time. Without a clock it goes on from the last time the app ran, or from the day
-- the firmware was built: MeshCore only needs it to go up.
function now()
  local t = os.time()
  clockSet = t > 1700000000
  return clockSet and t or base + (sys.millis() - baseAt) // 1000
end

local function guessTime(last)
  local d = sys.version // 1000 -- yymmdd
  local y, m, day = 2000 + d // 10000, d // 100 % 100, d % 100
  if m < 3 then y, m = y - 1, m + 12 end
  local days = 365 * y + y // 4 - y // 100 + y // 400 + (153 * (m - 3) + 2) // 5 + day - 719469
  base, baseAt = math.max(last or 0, days * 86400), sys.millis()
end

-- How long ago, in at most 4 characters.
function ago(t)
  local s = now() - t
  if s < 60 then return "now" elseif s < 3600 then return s // 60 .. "m"
  elseif s < 86400 then return s // 3600 .. "h" elseif s < 864000000 then return math.min(999, s // 86400) .. "d" end
  return "?"
end

-- text ----------------------------------------------------------------------------

-- What the screen's font (code page 437) has of other letters.
local LETTERS = "é\130â\131ä\132à\133å\134ç\135ê\136ë\137è\138ï\139î\140ì\141Ä\142Å\143É\144æ\145Æ\146ô\147ö\148ò\149û\150ù\151"
  .. "ÿ\152Ö\153Ü\154ü\129á\160í\161ó\162ú\163ñ\164Ñ\165¿\168¡\173ß\225°\248"
local SIGNS = { [0x2018] = "'", [0x2019] = "'", [0x201C] = '"', [0x201D] = '"', [0x2013] = "-", [0x2014] = "-",
  [0x2026] = "...", [0x2764] = "\3", [0x1F44D] = "+1", [0x200D] = "", [0xFE0F] = "", [0xA0] = " " }

-- Text from the air as the screen can show it: no control characters, UTF-8 taken
-- apart, a smiley for the many emoji faces and a block for what the font lacks.
function plain(str)
  str = str:gsub("[%c]", " ")
  if not utf8.len(str) then return (str:gsub("[\128-\255]", "\254")) end
  return (str:gsub("[\xC2-\xF4][\x80-\xBF]*", function(u)
    local code, at = utf8.codepoint(u), LETTERS:find(u, 1, true)
    if SIGNS[code] then return SIGNS[code] end
    if at and #u == 2 then return LETTERS:sub(at + 2, at + 2) end
    if code >= 0x1F3FB and code <= 0x1F3FF then return "" end -- a skin tone, after its emoji
    return code >= 0x1F600 and code <= 0x1F64F and "\2" or "\254"
  end))
end

-- `str` in lines of at most `w` characters, the first at most `w1`.
function wrap(str, w, w1)
  local lines, room, at = {}, w1 or w, 1
  while #str - at + 1 > room do
    local cut = str:sub(at, at + room):match("^.*() ") -- the last space that fits
    if not cut or cut == 1 then
      lines[#lines + 1] = str:sub(at, at + room - 1)
      at = at + room
    else
      lines[#lines + 1] = str:sub(at, at + cut - 2)
      at = at + cut
    end
    room = w
  end
  lines[#lines + 1] = str:sub(at)
  return lines
end

-- A color for a name, always the same one.
function colorOf(name)
  local n = 0
  for k = 1, #name do n = (n * 7 + name:byte(k)) % 1009 end
  return ({ C.cyan, C.yellow, C.pink, C.blue, C.orange })[n % 5 + 1]
end

-- drawing (Font0 is 6 x 8; 40 characters a line) -------------------------------------

function text(x, y, str, color)
  screen.text(x, y, str, color, 1)
  return x + #str * 6
end

function tag(x, y, str, bg)
  screen.rect(x, y - 1, #str * 6 + 1, 9, bg, true)
  text(x + 1, y, str, C.black)
  return x + #str * 6 + 1
end

function rule(y) screen.rect(0, y, 240, 1, C.dim, true) end

-- How many private messages wait, from anyone.
local function unreadPrivate()
  local n = 0
  for _, p in ipairs(mesh.people) do n = n + p.unread end
  return n
end

local function header()
  screen.rect(0, 0, 240, 10, C.navy, true)
  local x = text(2, 1, P.title or chat.who.name, C.yellow) + 8
  if not P.title then x = text(x, 1, "private", C.lgrey) + 8 end
  if sys.millis() < msgUntil then
    text(238 - 6 * math.min(#msg, 34), 1, msg:sub(1, 34), msgColor)
    return
  end
  if publicChat.unread > 0 and chat ~= publicChat then x = tag(x, 1, "PUBLIC " .. publicChat.unread, C.cyan) + 4 end
  local n = unreadPrivate()
  if n > 0 and page ~= "people" then tag(x, 1, "PEOPLE " .. n, C.green) end
  if not mesh.armed then text(172, 1, "listen only", C.orange) end
end

local function footer()
  screen.rect(0, 125, 240, 10, C.darkred, true)
  local x = 2
  for key, word in P.foot:gmatch("([^| ]+) ([^|]+)") do
    x = text(tag(x, 126, key, C.yellow) + 3, 126, word, C.white) + 5
  end
end

local function drawAsk()
  screen.rect(0, 0, 240, 135, C.darkred, true)
  if ask[1] == "switch" then
    screen.text(12, 12, "No antenna switch", C.white, 2)
    text(12, 42, "The antenna switch didn't answer.", C.white)
    text(12, 52, "Right for the old Cap LoRa868: it has", C.white)
    text(12, 62, "none. On a Cap LoRa-1262, sending now", C.white)
    text(12, 72, "could damage it: say no.", C.white)
    text(tag(12, 104, "y", C.green) + 4, 104, "it is a LoRa868", C.white)
  else
    screen.text(18, 12, "Is the antenna on?", C.white, 2)
    text(12, 40, "Sending without it can damage the", C.white)
    text(12, 50, "radio for good (M5Stack's warning).", C.white)
    text(12, 66, "Yes: you can write, and people who", C.lgrey)
    text(12, 76, "write to you get a receipt.", C.lgrey)
    text(12, 86, "No: the app only listens.", C.lgrey)
    text(tag(12, 104, "y", C.green) + 4, 104, "yes, it is on", C.white)
  end
  text(tag(130, 104, "any other key", C.yellow) + 4, 104, "no", C.white)
end

local function drawOff()
  screen.text(18, 14, "No LoRa radio", C.red, 2)
  text(12, 42, why, C.orange)
  text(12, 58, "Switch the Cardputer off, plug in the", C.white)
  text(12, 68, "Cap LoRa-1262 with its antenna on, and", C.white)
  text(12, 78, "switch it on again.", C.white)
  text(tag(12, 104, "ENT", C.yellow) + 4, 104, "try again", C.white)
end

local function drawScreen()
  screen.clear(C.black)
  if why then drawOff(); return end
  if ask then drawAsk(); return end
  P.draw()
  if not P.foot then return end -- HELP fills the screen
  header()
  footer()
end

-- pages ---------------------------------------------------------------------------

local function closePage()
  if P and P.leave then P.leave() end
  P = nil
  if chat ~= publicChat then chat = {} end
  collectgarbage() -- the old page goes before the new one comes
end

function openPage(name)
  closePage()
  page = name
  if name ~= "private" then chat = name == "public" and publicChat or {} end
  P = load(FILES[name])
  if P.enter then P.enter() end
  redraw()
end

function openChat(p)
  closePage()
  local list = load("store").load(p, MOST)
  p.unread = 0
  peopleAt = sys.millis() + 2000
  openPage("private")
  chat = { who = p, list = list, draft = p.draft or "", back = 0 }
end

-- sending -------------------------------------------------------------------------

-- Allows sending once the user says that the antenna is on, then does `after`.
local function arm(noSwitch, after)
  local ok, err = lora.arm(true, noSwitch)
  mesh.armed = ok and true or false
  if ok then
    beep(900, 60)
    if after then after() end
  elseif err == "no antenna switch" and not noSwitch then
    ask = { "switch", after }
    beep(400, 120)
  else
    say(tostring(err), C.red)
    buzz()
  end
end

-- Does `f` now if sending is allowed, or after a yes to the antenna question.
function whenArmed(f)
  if mesh.armed then f() else ask = { "antenna", f }; beep(400, 120); redraw() end
end

function toggleSending()
  if not mesh.armed then whenArmed(function() say("you can send now", C.green) end); return end
  lora.arm(false)
  mesh.armed = false
  beep(600, 60)
  say("listening only", C.orange)
end

local function keepMessage(c, m)
  m.at = now()
  c.list[#c.list + 1] = m
  if #c.list > MOST then table.remove(c.list, 1) end
  if c.back > 0 then c.back = c.back + 1 end -- reading older ones: stay there
end

local function store(p, m)
  if not load("store").add(p, m) then say("not saved: SD card error", C.red) end
end

-- Sends what was typed in the open chat.
function sendDraft()
  local words, c = chat.draft:match("^ *(.-) *$"), chat
  if words == "" then buzz(); return end
  whenArmed(function()
    local m, err
    if c.who then m, err = mesh.sendPrivate(c.who, words) else m = mesh.sendPublic(words) end
    if not m then say(tostring(err), C.red); buzz(); return end
    if c.who then c.who.keep = true end
    c.draft, c.back = "", 0
    keepMessage(c, m)
    store(c.who, m)
    beep(1000, 25)
  end)
end

function sayHello()
  local t = sys.millis()
  if helloAt and t < helloAt then say("wait " .. (helloAt - t) // 1000 + 1 .. " s: it travels far", C.orange); buzz(); return end
  whenArmed(function()
    mesh.advertise()
    helloAt = sys.millis() + HELLO_MS
    say("saying hello...")
    beep(1000, 25)
  end)
end

function saveMe()
  savedAt = sys.millis()
  if not load("store").saveMe(beeps) then say("not saved: SD card error", C.red) end
end

-- what the mesh tells -------------------------------------------------------------

mesh.now = now

function mesh.on_public(m)
  m.name, m.text = plain(m.name), plain(m.text)
  store(nil, m)
  keepMessage(publicChat, m)
  if chat ~= publicChat then publicChat.unread = publicChat.unread + 1 end
  beep(800, 40)
  redraw()
end

function mesh.on_private(p, m)
  m.name, m.text = p.name, plain(m.text)
  store(p, m)
  if chat.who == p then keepMessage(chat, m) else p.unread = p.unread + 1 end
  peopleAt = peopleAt or sys.millis() + 2000
  beep(1300, 120)
  redraw()
end

function mesh.on_people(p, new)
  if p and p.name then
    p.name = plain(p.name)
    if new and p.type == mesh.CHAT then say("new: " .. p.name:sub(1, 24), C.green) end
  end
  peopleAt = peopleAt or sys.millis() + 5000
  redraw()
end

function mesh.on_state(m)
  if m.advert then
    if m.state == "failed" then say("hello not sent: " .. tostring(m.why or "radio error"), C.red)
    elseif m.heard == 1 then say("a repeater passed your hello on", C.green)
    elseif m.heard == 0 then say("hello sent") end
    return
  end
  if m.heard < 5 then load("store").state(m.to, m) end
  if m.state == "delivered" then beep(1500, 40) end
  redraw()
end

-- lifecycle -----------------------------------------------------------------------

local function startRadio()
  local ok, err = lora.start()
  for name, v in pairs(RADIO) do
    if ok then ok, err = lora.set(name, v) end
  end
  if ok then ok, err = lora.receive() end
  why = not ok and tostring(err) or nil
  if why then return end
  local pub = crypto.identity()
  for _ = 1, 5 do -- MeshCore keeps keys that begin with 00 or FF for itself
    if pub and pub:byte(1) ~= 0 and pub:byte(1) ~= 255 then break end
    pub, err = crypto.new_identity()
  end
  if not pub then why = "no key: " .. tostring(err); return end
  mesh.start(pub)
  if mesh.name == "" then mesh.name = ("Cardputer-%02X%02X"):format(pub:byte(1, 2)) end
  ask = { "antenna" }
end

function on_start()
  screen.buffered(true)
  if not lora or not crypto or not private then
    why = "This app needs firmware 0.28 or newer."
    screen.clear(C.black)
    text(4, 60, why, C.white)
    screen.show()
    lora = nil
    return
  end
  collectgarbage("setpause", 120) -- clean up early: the firmware needs memory too
  local st = load("store")
  local name, last, snd = st.loadMe()
  if name then mesh.name, beeps = name, snd end
  mesh.lastTime(last)
  guessTime(last)
  st.loadPeople()
  publicChat.list = st.load(nil, MOST)
  startRadio()
  openPage("public")
  logAt = sys.millis() + LOG_EVERY_MS
  savedAt = sys.millis()
end

-- Arrow keys arrive as k.up.. with Fn, or as the plain ; . , / characters.
local ARROWS = { [";"] = "up", ["."] = "down", [","] = "left", ["/"] = "right" }

function on_key(k)
  if not lora then return end
  redraw()
  if why then
    if k.enter then startRadio(); beep(why and 300 or 900, 60) end
    return
  end
  local c = k.char and k.char:lower()
  if ask then
    local kind, after = ask[1], ask[2]
    ask = nil
    if c == "y" then arm(kind == "switch", after)
    else say("listening only", C.orange); beep(600, 60) end
    return
  end
  local arrow = k.up and "up" or k.down and "down" or k.left and "left" or k.right and "right"
  if k.tab then
    if P.tab and P.tab() then return end
    beep(700, 15)
    if page == "private" then openPage("people"); return end
    local n = 1
    for i, name in ipairs(ORDER) do if name == page then n = i % #ORDER + 1 end end
    helpAt, helpItem = 1, 1 -- HELP opens on its cheat sheet
    openPage(backTo or ORDER[n])
    backTo = nil
    return
  end
  if P.key(k, k.char, arrow or (not P.typing and c and ARROWS[c])) then return end
  if c == "?" and page ~= "help" then
    backTo, helpItem = page == "private" and "people" or page, 1
    -- the help pages: the cheat sheet, START HERE, then PUBLIC, PEOPLE, ME
    helpAt = ({ public = 3, private = 4, people = 4, me = 5 })[page]
    openPage("help")
  end
end

function on_frame()
  if not lora then return end
  local t = sys.millis()
  if not why then
    for _ = 1, 4 do
      local data, m = lora.packet()
      if not data then break end
      if m.crc_ok then
        signal = m
        mesh.receive(data)
      else mesh.count.damaged = mesh.count.damaged + 1 end
      if page == "me" then redraw() end
    end
    mesh.tick()
    if peopleAt and t >= peopleAt then
      peopleAt = nil
      if not load("store").savePeople() then say("not saved: SD card error", C.red) end
    end
    if t >= logAt then
      logAt = t + LOG_EVERY_MS
      load("log")("auto")
      saveMe() -- the time, for the next start without a clock
    end
  end
  if t >= drawAt then
    drawScreen()
    screen.show()
    drawAt = t + (t < msgUntil and msgUntil - t + 1 or 5000) -- the ages move on, a message goes
  end
end

function on_exit()
  if not lora or why then return end
  closePage()
  publicChat.list = {}
  collectgarbage()
  local st = load("store")
  st.savePeople()
  st.saveMe(beeps)
  load("log")("exit")
end
