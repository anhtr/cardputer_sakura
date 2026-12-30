-- MeshCore's packets and what to do with them: the Public channel, adverts, and
-- private messages with their receipts. No screen in here, so tests/ and a computer
-- can run it. The format is MeshCore's own (docs/packet_format.md and docs/payloads.md
-- in https://github.com/meshcore-dev/MeshCore, MIT license, (c) 2025 Scott Powell /
-- rippleradios.com), written anew in Lua and checked against its code.
--
-- main.lua sets M.now (Unix time) and the M.on_* functions, calls M.receive() for every
-- packet and M.tick() every frame.

local M = {
  people = {},      -- newest advert last: { pub, name, type, ts, seen, hops, path, plen, keep, unread, secret }
  queue = {},       -- packets waiting to be sent: { raw, at, msg }
  count = { heard = 0, damaged = 0, adverts = 0, public = 0, private = 0, receipts = 0, other = 0,
    sent = 0, failed = 0, passed_on = 0, delivered = 0, unanswered = 0 },
  name = "",
}

-- What a packet carries.
local TXT, ACK, ADVERT, GRP_TXT, PATH, MULTI = 2, 3, 4, 5, 8, 10
M.CHAT, M.REPEATER, M.ROOM, M.SENSOR = 1, 2, 3, 4 -- what a node is, from its advert
M.MAX_TEXT = 160        -- bytes of text in a message
M.MAX_NAME = 24         -- of our own name; an advert has room for 31
local MAX_PEOPLE = 30   -- kept at most, about 200 bytes each
local SEEN = 96         -- packets remembered, so that a copy counts once
local TRIES = 3         -- for a private message
local REPLY_MS, PATH_MS = 200, 500 -- how long MeshCore waits before a receipt, and before a path
local CLEAR_MS = 4000   -- the longest to wait for a quiet channel

-- The Public channel's key, the same in every MeshCore device.
local PUBLIC = "\x8b\x33\x87\xe9\xc5\xcd\xea\x6a\xc9\xe5\xed\xba\xa1\x15\xcd\x72"
local publicHash

-- packets ---------------------------------------------------------------------------

-- A packet taken apart, or nil if it isn't one.
function M.parse(raw)
  local head = raw:byte(1)
  if not head or head >> 6 ~= 0 then return nil end -- a later version of the format
  local route = head & 3
  local at = (route == 0 or route == 3) and 6 or 2 -- after the region's code, if there is one
  local plen = raw:byte(at)
  if not plen or plen >> 6 == 3 then return nil end
  local bytes = (plen & 63) * ((plen >> 6) + 1)
  if bytes > 64 or at + bytes > #raw or #raw - at - bytes > 184 then return nil end
  return { type = head >> 2 & 15, flood = route < 2, plen = plen, hops = plen & 63,
    path = raw:sub(at + 1, at + bytes), payload = raw:sub(at + bytes + 1) }
end

-- A packet to send: along `path`, or to everyone in reach when there is none.
function M.build(type, payload, path, plen)
  if not path then return string.char(type << 2 | 1, 0) .. payload end
  return string.char(type << 2 | 2, plen) .. path .. payload
end

-- What makes two copies of a packet the same, whatever way they came.
local function idOf(type, payload) return crypto.sha256(string.char(type) .. payload):sub(1, 8) end

-- Encrypts and adds the check in front; `open` undoes it, or returns nil.
function M.seal(secret, plain)
  local data = crypto.aes(secret:sub(1, 16), plain .. ("\0"):rep(-#plain % 16))
  return crypto.hmac(secret, data):sub(1, 2) .. data
end

function M.open(secret, sealed)
  local data = sealed:sub(3)
  if #data == 0 or #data % 16 ~= 0 or crypto.hmac(secret, data):sub(1, 2) ~= sealed:sub(1, 2) then return nil end
  return crypto.aes(secret:sub(1, 16), data, true)
end

-- An advert's data: what the node is and its name, or nil without a name.
local function readAppData(d)
  local flags = d:byte(1)
  if not flags or flags & 0x80 == 0 then return nil end
  local at = 2 + (flags & 0x10 ~= 0 and 8 or 0) + (flags & 0x20 ~= 0 and 2 or 0) + (flags & 0x40 ~= 0 and 2 or 0)
  local name = d:sub(at):match("^[^\0]*")
  if name == "" then return nil end
  return flags & 15, name
end

-- time ------------------------------------------------------------------------------

-- MeshCore tells messages apart by their time, so it only ever goes up.
local lastTime = 0
local function newTime()
  lastTime = math.max(M.now(), lastTime + 1)
  return lastTime
end
function M.lastTime(v) lastTime = math.max(lastTime, v or 0); return lastTime end

-- packets heard before --------------------------------------------------------------

local seen, order, orderAt = {}, {}, 0
-- Remembers a packet; `msg` is the message it was sent for. False if it was known.
local function remember(id, msg)
  if seen[id] then return false end
  orderAt = orderAt % SEEN + 1
  if order[orderAt] then seen[order[orderAt]] = nil end
  order[orderAt], seen[id] = id, msg or true
  return true
end

-- sending ---------------------------------------------------------------------------

local onAir, onAirAt -- the packet being sent, and the counts before it

-- Puts a packet in the queue. `msg` is told how it goes: msg.state.
local function send(type, payload, to, delay, msg)
  local raw = to and to.plen and M.build(type, payload, to.path, to.plen) or M.build(type, payload)
  remember(idOf(type, payload), msg)
  M.queue[#M.queue + 1] = { raw = raw, at = sys.millis() + (delay or 0), msg = msg }
end

local function changed(msg, state)
  if msg.state == state or msg.state == "delivered" then return end
  msg.state = state
  M.on_state(msg)
end

-- Is someone else sending? The radio says when it hears a packet begin (its
-- preamble), when it has read its length, and when it is complete.
local pre, open, skew, preAt, openAt = nil, 0, 0, 0, 0
local function busy(now)
  local st = lora.status()
  if st.preambles ~= pre then pre, preAt = st.preambles, now end
  if st.headers - st.packets ~= open then open, openAt = st.headers - st.packets, now end
  if open < skew or now - openAt > 900 then skew = open end -- that one never got complete
  return open > skew or now - preAt < 150
end

local function sendNext(now)
  if onAir then
    local st = lora.status()
    if st.mode == "tx" then return end
    local ok, msg = st.sent > onAirAt, onAir.msg
    onAir = nil
    M.count[ok and "sent" or "failed"] = M.count[ok and "sent" or "failed"] + 1
    if msg then
      msg.sentAt = now
      if msg.to then -- how long until the receipt should be here, as MeshCore reckons
        local air = lora.airtime(msg.size)
        msg.dueAt = now + math.floor(500 + (msg.hops and (air * 6 + 250) * (msg.hops + 1) or air * 16))
      end
      changed(msg, ok and "sent" or "failed")
    end
    return
  end
  local first
  for k, q in ipairs(M.queue) do
    if q.at <= now and (not first or q.at < M.queue[first].at) then first = k end
  end
  if not first or not M.armed then return end
  local q = M.queue[first]
  if busy(now) and now - q.at < CLEAR_MS then return end
  local before = lora.status().sent
  local ok, err = lora.send(q.raw)
  if not ok and err == "sending" then return end
  table.remove(M.queue, first)
  if ok then onAir, onAirAt = q, before; return end
  M.count.failed = M.count.failed + 1
  if q.msg then q.msg.why = err; changed(q.msg, "failed") end
end

-- One try of a private message. The try's number is part of it, so each try has a
-- receipt of its own; one for any of them will do.
local function try(msg)
  local p, n = msg.to, msg.tries
  msg.tries, msg.dueAt = n + 1, nil
  if n == TRIES - 1 then p.path, p.plen = nil, nil; M.on_people() end -- the way we know may be gone
  local plain = string.pack("<I4B", msg.ts, n) .. msg.raw
  msg.receipts[crypto.sha256(plain .. M.pub):sub(1, 4)] = true
  local payload = p.pub:sub(1, 1) .. M.pub:sub(1, 1) .. M.seal(M.secret(p), plain)
  msg.size, msg.hops = 2 + #payload + #(p.path or ""), p.plen and p.plen & 63
  send(TXT, payload, p, 0, msg)
end

local waiting = {} -- private messages without a receipt yet

function M.sendPublic(text)
  local ts = newTime()
  local msg = { out = true, name = M.name, text = text, ts = ts, state = "waiting", heard = 0 }
  local plain = string.pack("<I4B", ts, 0) .. M.name .. ": " .. text
  send(GRP_TXT, publicHash .. M.seal(PUBLIC .. ("\0"):rep(16), plain), nil, 0, msg)
  return msg
end

function M.sendPrivate(p, text)
  if not M.secret(p) then return nil, "bad key" end
  local msg = { out = true, name = M.name, text = text, raw = text, ts = newTime(), state = "waiting", to = p,
    tries = 0, receipts = {}, heard = 0 }
  waiting[#waiting + 1] = msg
  try(msg)
  return msg
end

-- Tells the mesh our name and key, so that others can write to us.
function M.advertise()
  local ts = string.pack("<I4", newTime())
  local data = "\x81" .. M.name
  local msg = { out = true, advert = true, state = "waiting", heard = 0 }
  send(ADVERT, M.pub .. ts .. crypto.sign(M.pub .. ts .. data) .. data, nil, 0, msg)
  return msg
end

-- people ----------------------------------------------------------------------------

-- The secret we share with someone, worked out once (it takes the longest).
function M.secret(p)
  p.secret = p.secret or crypto.shared(p.pub)
  return p.secret
end

function M.find(pub)
  for _, p in ipairs(M.people) do if p.pub == pub then return p end end
end

-- Makes room: what can't be written to goes first, then who was heard longest ago. Never someone
-- with messages.
local function makeRoom()
  if #M.people < MAX_PEOPLE then return true end
  local worst
  for k, p in ipairs(M.people) do
    local w = worst and M.people[worst]
    if not p.keep and (not w or (p.type ~= M.CHAT and w.type == M.CHAT)
        or ((p.type == M.CHAT) == (w.type == M.CHAT) and p.seen < w.seen)) then worst = k end
  end
  if worst then table.remove(M.people, worst) end
  return worst ~= nil
end

local function onAdvert(pk)
  local d = pk.payload
  local pub, data = d:sub(1, 32), d:sub(101, 132)
  if #d < 101 or pub == M.pub then return end
  local kind, name = readAppData(data)
  local ts = string.unpack("<I4", d, 33)
  if not kind or not crypto.verify(pub, d:sub(1, 36) .. data, d:sub(37, 100)) then return end
  local p = M.find(pub)
  if p and ts <= p.ts then return end -- an old one, sent again by someone
  M.count.adverts = M.count.adverts + 1
  local new = not p
  if new then
    if not makeRoom() then return end
    p = { pub = pub, unread = 0 }
    M.people[#M.people + 1] = p
  end
  p.name, p.type, p.ts, p.seen, p.hops = name, kind, ts, M.now(), pk.hops
  M.on_people(p, new)
end

-- receiving -------------------------------------------------------------------------

local function onReceipt(code)
  for k, msg in ipairs(waiting) do
    if msg.receipts[code] then
      table.remove(waiting, k)
      M.count.delivered = M.count.delivered + 1
      changed(msg, "delivered")
      return msg.to
    end
  end
end

-- Tells someone the way their packet took, so that they needn't ask everyone next time,
-- with a receipt or without one.
local function sendPath(p, pk, receipt, to, delay)
  local plain = string.char(pk.plen) .. pk.path .. (receipt and string.char(ACK) .. receipt or "\xff" .. crypto.random(4))
  send(PATH, p.pub:sub(1, 1) .. M.pub:sub(1, 1) .. M.seal(M.secret(p), plain), to, delay)
end

local got, gotAt = {}, 0 -- the last private messages, to know a second try
local function onText(p, pk, plain)
  local ts, flags = string.unpack("<I4B", plain)
  if flags >> 2 ~= 0 then return end -- a command, or a room's message
  local text = plain:sub(6):match("^[^\0]*")
  M.count.private = M.count.private + 1
  p.seen = M.now()
  local receipt = crypto.sha256(plain:sub(1, 5 + #text) .. p.pub):sub(1, 4)
    .. (plain:sub(7 + #text, 7 + #text) .. "\0"):sub(1, 1) .. crypto.random(1)
  if M.armed then
    if pk.flood then sendPath(p, pk, receipt, nil, REPLY_MS) else send(ACK, receipt, p, REPLY_MS) end
  end
  local id = p.pub:sub(1, 4) .. ts .. text
  for _, g in ipairs(got) do if g == id then return end end
  gotAt = gotAt % 16 + 1
  got[gotAt] = id
  p.keep = true
  M.on_private(p, { name = p.name, text = text, ts = ts })
end

local function onPath(p, pk, plain)
  local plen = plain:byte(1)
  local bytes = (plen & 63) * ((plen >> 6) + 1)
  if plen >> 6 == 3 or bytes > 64 or #plain < bytes + 2 then return end
  p.path, p.plen = plain:sub(2, 1 + bytes), plen
  M.on_people(p)
  if plain:byte(2 + bytes) & 15 == ACK then onReceipt(plain:sub(3 + bytes, 6 + bytes)) end
  -- It came by asking everyone, so they don't know the way to us yet.
  if pk.flood and M.armed then sendPath(p, pk, nil, p, PATH_MS) end
end

-- Takes in a packet as the radio gave it. Returns what it was, for the log.
function M.receive(raw)
  local c = M.count
  c.heard = c.heard + 1
  local pk = M.parse(raw)
  if not pk then c.other = c.other + 1; return end
  local type, d = pk.type, pk.payload
  if type == MULTI and #d >= 5 and d:byte(1) & 15 == ACK then type, d = ACK, d:sub(2) end
  local id = idOf(type, d)
  local mine = seen[id]
  if mine then -- our own, passed on by a repeater, is the sign that it got into the mesh
    if mine ~= true and pk.flood then
      mine.heard = mine.heard + 1
      if mine.heard == 1 then c.passed_on = c.passed_on + 1 end
      M.on_state(mine)
    end
    return
  end
  if type == ACK then
    remember(id)
    c.receipts = c.receipts + 1
    local p = onReceipt(d:sub(1, 4))
    if p and pk.flood and p.plen and M.armed then sendPath(p, pk, nil, p, 3000) end
    return
  end
  if not pk.flood and pk.hops > 0 then return end -- on its way to someone else
  remember(id)
  if type == GRP_TXT then
    local plain = d:sub(1, 1) == publicHash and M.open(PUBLIC .. ("\0"):rep(16), d:sub(2))
    if not plain or #plain < 5 or plain:byte(5) >> 2 ~= 0 then c.other = c.other + 1; return end
    c.public = c.public + 1
    local line = plain:sub(6):match("^[^\0]*")
    local name, text = line:match("^(.-): (.*)$")
    M.on_public({ name = name or "?", text = text or line, ts = string.unpack("<I4", plain), hops = pk.hops })
  elseif type == ADVERT then onAdvert(pk)
  elseif (type == TXT or type == PATH) and #d > 4 and d:sub(1, 1) == M.pub:sub(1, 1) then
    for _, p in ipairs(M.people) do
      if p.pub:sub(1, 1) == d:sub(2, 2) and M.secret(p) then
        local plain = M.open(p.secret, d:sub(3))
        if plain then
          (type == TXT and onText or onPath)(p, pk, plain)
          return
        end
      end
    end
    c.other = c.other + 1 -- from someone whose advert we haven't heard
  else c.other = c.other + 1 end
end

-- Every frame: sends what is due, and tries a private message again.
function M.tick()
  local now = sys.millis()
  sendNext(now)
  for k = #waiting, 1, -1 do
    local msg = waiting[k]
    if msg.dueAt and now > msg.dueAt then
      if msg.tries < TRIES then try(msg)
      else
        msg.dueAt = nil -- a late receipt still counts
        M.count.unanswered = M.count.unanswered + 1
        changed(msg, "unanswered")
      end
    elseif msg.state == "failed" then table.remove(waiting, k) end
  end
  if #waiting > 10 then table.remove(waiting, 1) end
end

-- Is there still something of ours to send?
function M.sending() return onAir ~= nil or #M.queue > 0 end

function M.start(pub)
  M.pub = pub
  publicHash = crypto.sha256(PUBLIC):sub(1, 1)
end

return M
