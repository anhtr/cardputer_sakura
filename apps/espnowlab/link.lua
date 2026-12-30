-- The messages: who is there, pings, the speed test, texts. main.lua loads it once. What the
-- messages look like is written down in companions/yellow_display/src/node.h, the other end.
--
-- The app says hello to everyone every second, and five times a second while nobody
-- answers: a device looks for it from channel to channel.

local HEAD = "<c2BBI2BB"             -- "EL", version, type, number, code of the speed to answer at, flags
local HELLO_MS, LOOK_MS = 1000, 200
local GONE_MS = 3500                 -- no answer for this long: the device is out of reach
local PING_WAIT_MS = 250             -- the biggest message at 1 Mbit/s takes 25 ms there and back, more with retries
local ASK_MS, ASKS = 120, 8          -- for the result of a speed test
local TEXT_MS, TEXT_TRIES = 400, 6
PINGS, SPEED_MS = 50, 1000

peers = {}                           -- { mac, name, seen, rssi, noise, theirs (dBm there), max, presses }
peerAt = 1                           -- the one the tests are with
ping, speed = nil, nil               -- the last results: see sumUp() and speedDone()
last, others = nil, 0                -- the last message: { data, its table }; messages that are not ours
heardAt = 0                          -- when the last message of the device came
-- The signal since the last log row.
win = { n = 0, sum = 0 }

-- Numbers start anywhere, so that the other end doesn't take a restarted app for the old one.
local seq = sys.millis() & 0xFFFF
local helloAt, helloDue = 0, true
local run                            -- the test that runs: { kind = "ping" or "speed", ... }
local outbox                         -- TALK's line that is on its way: { line, seq, at, tries }

local function nextSeq()
  seq = seq + 1 & 0xFFFF
  return seq
end

local function message(kind, number, body, rate, flags)
  return string.pack(HEAD, "EL", 1, kind:byte(), number, rate or 0, flags or 0) .. (body or "")
end

-- the devices -----------------------------------------------------------------------

function peer() return peers[peerAt] end
function linked(p, now) return p and (now or sys.millis()) - p.seen < GONE_MS end
-- The longest message both ends take.
function longest() return math.min(espnow.status().max or 250, peer() and peer().max or 1470) end

function nextPeer()
  if #peers < 2 then say(#peers == 0 and "nobody is there yet" or "there is only one", C.orange); buzz(); return end
  if testRuns() then say("the test is running", C.orange); buzz(); return end
  peerAt = peerAt % #peers + 1
  forgetTests()
  say("now with " .. peer().name)
  beep(700 + 100 * peerAt, 40)
end

local function known(mac)
  for k, p in ipairs(peers) do if p.mac == mac then return p, k end end
end

local function heard(info, body)
  local p = known(info.from)
  if not p then
    if #peers == 8 then return end
    p = { mac = info.from, name = info.from:gsub(":", ""):sub(-4), max = 250, presses = 0 }
    peers[#peers + 1] = p
    say("found " .. p.name, C.green)
    beep(1200, 60)
  end
  p.seen, p.rssi, p.noise = sys.millis(), info.rssi, info.noise
  if #body >= 5 then p.max, p.theirs, p.theirNoise = string.unpack("<I2bb", body) end
  if p == peer() then
    win.n, win.sum = win.n + 1, win.sum + p.rssi
    win.lo, win.hi = math.min(win.lo or p.rssi, p.rssi), math.max(win.hi or p.rssi, p.rssi)
  end
  -- A size that the other end can't take.
  while SIZES[s.size] > longest() do s.size = s.size - 1 end
end

local function hello(channel)
  return espnow.send(nil, message("H", nextSeq(), string.char(channel)), RATES[1])
end

-- settings the radio has ---------------------------------------------------------------

function setPower(n)
  local ok, err = wifi.tx_power(TXS[n])
  if not ok then failed("tx power", err) end
  return ok
end

-- Tells the other end, which goes along at once, and moves. If it didn't hear that, it finds
-- the new channel by itself in a few seconds.
function moveTo(channel)
  for _ = 1, 3 do
    for _ = 1, 20 do
      local ok, err = hello(channel)
      if ok or err ~= "busy" then break end
      sys.sleep(2)
    end
  end
  local ok, err
  for _ = 1, 50 do -- until the three are out
    ok, err = espnow.channel(channel)
    if ok or err ~= "busy" then break end
    sys.sleep(2)
  end
  if not ok then failed("channel", err) end
  helloDue = true
  return ok
end

-- tests -------------------------------------------------------------------------------

-- WALK's pings are soft: anything else may go in between, and ends them.
function testRuns(any) return busy or run ~= nil and (any or not run.soft) end
function stopTest(soft) if run and (run.soft or not soft) then run = nil end end
function forgetTests() ping, speed = nil, nil end

-- Who a test's messages go to, and the flag that asks for answers in the same way.
local function route() if s.acks then return peer().mac, 0 end return nil, 1 end

local function ready(what)
  if testRuns() then say("the test is running", C.orange); buzz(); return false end
  if not linked(peer()) then failed(what, "nobody answers"); return false end
  return true
end

-- times: ms or false each. Average, lowest, highest, and jitter, the average change from one to the next.
function sumUp(times)
  local r, n, sum, jumps, jn, before = { lost = 0, count = #times }, 0, 0, 0, 0, nil
  for _, t in ipairs(times) do
    if not t then r.lost, before = r.lost + 1, nil
    else
      n, sum, r.min, r.max = n + 1, sum + t, math.min(r.min or t, t), math.max(r.max or t, t)
      if before then jumps, jn = jumps + math.abs(t - before), jn + 1 end
      before = t
    end
  end
  r.loss = #times > 0 and r.lost * 100 // #times or 0
  if n > 0 then r.avg = sum / n end
  if jn > 0 then r.jitter = jumps / jn end
  return r
end

-- `count` pings, one after the other; then done(result).
function pings(count, done, soft)
  run = { kind = "ping", count = count, done = done, times = {}, mac = peer().mac, soft = soft }
end

-- As fast as it goes for `ms`; then done(result), nil if no result came.
function burst(ms, done)
  run = { kind = "speed", ms = ms, done = done, seq = nextSeq(), mac = peer().mac, asks = 0 }
end

function startPings()
  if not ready("ping") then return end
  beep(1200)
  pings(PINGS, function(r)
    ping = r
    if r.lost == r.count then failed("ping", "no answers")
    else
      say(string.format("%d of %d lost, %.1f ms", r.lost, r.count, r.avg))
      beep(1200, 40)
    end
    log("ping")
  end)
end

function startSpeed()
  if not ready("speed") then return end
  beep(1200)
  burst(SPEED_MS, function(r)
    speed = r
    if not r then failed("speed", "no result came back")
    else
      say(string.format("%.0f KB/s, %d of %d lost", r.kbps, r.lost, r.sent))
      beep(1200, 40)
    end
    log("speed")
  end)
end

local function finish(r)
  local done = run.done
  run = nil
  redraw()
  done(r)
end

local function pingTick(now)
  if run.at then
    if now - run.at < PING_WAIT_MS then return end
    run.times[#run.times + 1], run.at = false, nil -- lost
  end
  redraw()
  if #run.times >= run.count then finish(sumUp(run.times)); return end
  local to, flags = route()
  run.seq = nextSeq()
  local body = ("."):rep(math.max(0, SIZES[s.size] - 8))
  local us, err = espnow.send(to, message("P", run.seq, body, CODES[s.rate], flags), RATES[s.rate])
  if us then run.at, run.us = now, us
  elseif err ~= "busy" then run = nil; failed("ping", err) end
end

local function speedTick(now)
  if not run.started then
    local to = route()
    local ok, err = espnow.burst(to, message("B", run.seq), SIZES[s.size], run.ms, RATES[s.rate])
    if ok then run.started = true
    elseif err ~= "busy" then run = nil; failed("speed", err) end
    return
  end
  local st = espnow.status()
  if st.bursting then return end
  run.sent, run.us = run.sent or st.burst_sent, run.us or st.burst_us
  if now < (run.askAt or 0) then return end
  if run.asks == ASKS then finish(nil); return end
  run.asks, run.askAt = run.asks + 1, now + ASK_MS
  espnow.send(run.mac, message("R", run.seq), RATES[1])
end

local function reported(body)
  local count, bytes = string.unpack("<I2I4", body)
  -- What came in, over the time it took to send. Time on the way doesn't matter over a second.
  finish { sent = run.sent, lost = math.max(0, run.sent - count), kbps = bytes / 1.024 / (run.us / 1000), count = count,
    loss = run.sent > 0 and math.max(0, run.sent - count) * 100 // run.sent or 0 }
end

-- texts -------------------------------------------------------------------------------

local LINES = 9
function addLine(who, str)
  local l = { who = who, text = str }
  lines[#lines + 1] = l
  if #lines > LINES then table.remove(lines, 1) end
  redraw()
  return l
end

function sendText(str)
  if outbox then say("one at a time", C.orange); buzz(); return false end
  if not linked(peer()) then failed("text", "nobody answers"); return false end
  outbox = { line = addLine("me", str), seq = nextSeq(), at = 0, tries = 0, mac = peer().mac }
  return true
end

local function textTick(now)
  if now < outbox.at then return end
  if outbox.tries == TEXT_TRIES then
    outbox.line.state, outbox = "lost", nil
    buzz()
    redraw()
    return
  end
  if espnow.send(outbox.mac, message("T", outbox.seq, outbox.line.text), RATES[1]) then
    outbox.tries, outbox.at = outbox.tries + 1, now + TEXT_MS
  end
end

-- what comes in -------------------------------------------------------------------------

local function receive(data, info)
  last = { data, info }
  if #data < 8 or data:sub(1, 3) ~= "EL\1" then others = others + 1; return end
  local _, _, kind, number = string.unpack(HEAD, data)
  kind = string.char(kind)
  local body = data:sub(9)
  if kind == "h" then heard(info, body); return end
  local p = known(info.from)
  if not p then return end
  p.seen = sys.millis()
  if kind == "p" and #body >= 8 then
    p.rssi, p.noise = info.rssi, info.noise
    p.theirs, p.theirNoise = string.unpack("<bb", body)
    if run and run.kind == "ping" and run.at and number == run.seq and info.from == run.mac then
      run.times[#run.times + 1], run.at = (info.us - run.us) / 1000, nil
    end
  elseif kind == "r" and #body >= 11 then
    if run and run.kind == "speed" and run.sent and number == run.seq and info.from == run.mac then reported(body) end
  elseif kind == "g" then
    if outbox and number == outbox.seq then
      outbox.line.state, outbox = "ok", nil
      beep(1200, 40)
      redraw()
    end
  elseif kind == "K" then
    p.presses = p.presses + 1
    say(p.name .. ": button, " .. number .. " so far", C.pink)
    addLine(p.name, "pressed its button (" .. number .. ")")
    beep(900, 40)
    beep(1500, 60)
  end
end

function linkTick(now)
  for _ = 1, 20 do
    local data, info = espnow.message()
    if not data then break end
    receive(data, info)
  end
  if run then
    if not linked(peers[1] and known(run.mac), now) and run.kind == "ping" and #run.times > 20 and sumUp(run.times).loss == 100 then
      finish(sumUp(run.times)) -- nobody there any more
    elseif run.kind == "ping" then pingTick(now) else speedTick(now) end
  end
  if outbox then textTick(now) end
  -- Not in the middle of a speed test: the radio is busy.
  if (helloDue or now >= helloAt) and not espnow.status().bursting and hello(s.channel) then
    helloDue, helloAt = false, now + (linked(peer(), now) and HELLO_MS or LOOK_MS)
  end
end

-- How far the running test is: "12 of 50", or nil.
function progress()
  if not run or run.soft then return nil end
  return run.kind == "ping" and #run.times .. " of " .. run.count or "sending"
end
