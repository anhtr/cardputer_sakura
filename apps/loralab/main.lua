-- LoRa Lab
-- version: 0.1
-- category: hardware
-- Try the LoRa radio on M5Stack's Cap LoRa-1262 (SX1262) by hand: every radio
-- setting on a key, live signal strength, received packets, a scan of the
-- band, the chip's registers, and test packets (ADR 0036).
--
-- Tab switches pages: SET (the settings), RX (signal and packets), SCAN (the
-- 902-928 MHz band), RAW (the chip's own state), HELP. On SET, up/down pick a
-- row and left/right change it (Fn or the plain ; . , / keys). The letter
-- keys are shortcuts that work on every page and move the cursor to their row:
--   p      preset: lab, Meshtastic LongFast, LoRaWAN uplink, 500 kHz
--   1 / q  frequency up/down         f      frequency step
--   2 / w  bandwidth                 3 / e  spreading factor
--   4 / r  coding rate               5 / t  sync word
--   6 / y  preamble                  c      packet CRC
--   i      inverted IQ               b      boosted receiver gain
--   o      low data rate opt.        7 / u  transmit power
--   8 / j  over-current limit        9 / h  scan time per step
--   l      listen down to 863 MHz    k      key beeps
--   a      arm transmitting (asks whether the antenna is on)
--   s      send one test packet (only when armed)
--   Del    reset everything     Enter  write a log row
-- On SCAN, left/right move the marker and g tunes to it. The scan listens at
-- steps no wider than the bandwidth, so a narrow one takes longer; each bar is
-- the strongest reading in its 0.5 MHz.
--
-- NEVER send without the antenna: M5Stack warns it can damage the radio. The
-- firmware sends only what the US allows without a license (ADR 0038): inside
-- 902-928 MHz, and below 500 kHz bandwidth at -7 dBm or less. That counts on the
-- cap's own antenna. The limit break only lets it listen lower. Leaving the app (Fn+Esc) puts the radio to sleep.
--
-- Log rows (Enter, each packet received, sent or failed to send, and every
-- 60 s) go to log_b<boot>.csv in the app's data folder. No setting is saved.

local C = {
  white = screen.WHITE, black = screen.BLACK, navy = screen.NAVY,
  yellow = screen.rgb(255, 255, 0), red = screen.rgb(255, 64, 64), orange = screen.rgb(255, 165, 0),
  grey = screen.rgb(128, 128, 128), lgrey = screen.rgb(170, 170, 170), green = screen.rgb(64, 224, 96),
  darkred = screen.rgb(72, 16, 16), dim = screen.rgb(73, 73, 85), cyan = screen.rgb(0, 255, 255),
}

local BWS = { 7.8, 10.4, 15.6, 20.8, 31.25, 41.7, 62.5, 125, 250, 500 }
local STEPS = { 0.025, 0.1, 0.2, 0.5, 1, 5 }      -- MHz
local SYNCS = { 0x12, 0x34, 0x2B }
local SYNC_NAMES = { "private", "LoRaWAN", "Meshtastic" }
local PREAMBLES = { 8, 12, 16, 32 }
local OCPS = { 60, 80, 100, 120, 140 }            -- mA
local DWELLS = { 300, 1000, 2000, 4000 }          -- us per scan step
local LDROS = { "auto", "off", "on" }             -- lora.set("ldro"): 2, 0, 1
local LDRO_CODE = { 2, 0, 1 }
local QUIET_DBM = -7   -- the most below 500 kHz: the firmware sends nothing louder
local MAX_DBM = 22
local N = 150          -- signal readings kept: the graph is 1 px each
local FLOOR_N = 64     -- readings in the noise floor
local SCAN_LO, SCAN_STEP, SCAN_N = 902.0, 0.5, 53
local LOG_EVERY_MS = 60000

-- What each preset sets. Meshtastic: its US default (LongFast, slot 20);
-- LoRaWAN: channel 0 of the US plan's second block, as The Things Network uses.
local PRESETS = {
  { name = "lab", freq = 915.0, bw = 8, sf = 9, cr = 5, sync = 1, pre = 1 },
  { name = "Meshtastic", freq = 906.875, bw = 9, sf = 11, cr = 5, sync = 3, pre = 3 },
  { name = "LoRaWAN up", freq = 903.9, bw = 8, sf = 7, cr = 5, sync = 2, pre = 1 },
  { name = "500 kHz", freq = 915.0, bw = 10, sf = 9, cr = 5, sync = 1, pre = 1 },
}

local D = { preset = 1, freq = 915.0, step = 3, bw = 8, sf = 9, cr = 5, sync = 1, pre = 1, crc = true,
  iq = false, boost = false, ldro = 1, power = QUIET_DBM, ocp = 5, dwell = 2, limit = false, sound = true }
local s = {}
local page = "set"          -- set, rx, scan, raw, help
local PAGES = { set = "rx", rx = "scan", scan = "raw", raw = "help", help = "set" }
local cursor = 1
local msg, msgColor, msgUntil = "", C.white, 0
local on = false            -- the radio is running
local why = ""              -- why not
local asking = false        -- the antenna question is up
local armed = false
local noSwitch = false      -- the user said this cap has no antenna switch
local sending = nil         -- { text, sent, errors }: a packet on the air, and the counts before it

-- readings
local ring, ringAt, ringN = {}, 0, 0
local rssi, floorDbm, peakDbm = nil, nil, nil
local st, info = nil, nil
local pkts = {}             -- newest first: { n, t, len, rssi, snr, signal, fe, ok, data }
local pktN, sentN = 0, 0
local scan, hold, scanAt, sweeps, mark = {}, {}, 0, 0, 27
local binMax = nil          -- the strongest reading of the step being scanned
local regs, regsAt = {}, 0
local mvRing, mvAt = {}, 1
local mvHist, histAt = {}, 0
local changedAt = 0
local rows, logAt, readAt, drawAt = 0, 0, 0, 0
local logName = "log_b" .. tostring(sys.boot or 0) .. ".csv"

local function copy(t)
  local r = {}
  for k, v in pairs(t) do r[k] = v end
  return r
end

-- sound ---------------------------------------------------------------------------

local function beep(freq, ms) if s.sound then sound.tone(freq, ms or 30) end end
local function blip(frac) beep(300 + math.floor(1500 * math.max(0, math.min(1, frac))), 25) end
local function buzz() beep(160, 120) end
local function toggled(v) beep(v and 900 or 600, 60) end

local function say(text, color)
  msg, msgColor, msgUntil = text, color or C.white, sys.millis() + 4000
end

-- settings ------------------------------------------------------------------------

local function settingChanged()
  changedAt = sys.millis()
  mvRing, mvAt = {}, 1
  mvHist, histAt = {}, changedAt + 5000
  ring, ringAt, ringN, floorDbm, peakDbm = {}, 0, 0, nil, nil
  scan, hold, scanAt, sweeps, binMax = {}, {}, 0, 0, nil
end

local function push(name, value)
  local ok, err = lora.set(name, value)
  if not ok then
    say(name .. ": " .. tostring(err), C.red)
    buzz()
  end
  return ok
end

local function maxPower(bw) return BWS[bw] >= 500 and MAX_DBM or QUIET_DBM end

-- Would the firmware send here? Two bandwidths from the band's edges.
local function maySend()
  local keep = BWS[s.bw] / 500
  return s.freq >= 902 + keep and s.freq <= 928 - keep
end

-- Brings the power down to what bandwidth `bw` allows, before it is used.
local function capPower(bw)
  local most = maxPower(bw)
  if s.power <= most then return true end
  if not push("power", most) then return false end
  s.power = most
  say("power down to " .. most .. " dBm", C.orange)
  return true
end

local function indexOf(list, v)
  for k, x in ipairs(list) do if math.abs(x - v) < 0.01 then return k end end
  return 1
end

-- What the radio really has, into `s`: after a change that failed half way.
local function resync()
  local i = lora.info()
  if not i then return end
  s.freq, s.bw, s.sf, s.cr = i.freq, indexOf(BWS, i.bw), i.sf, i.cr
  s.sync, s.pre = indexOf(SYNCS, i.sync), indexOf(PREAMBLES, i.preamble)
  s.crc, s.iq, s.boost, s.ldro = i.crc, i.iq, i.boost, indexOf(LDRO_CODE, i.ldro)
  s.power, s.ocp = i.power, indexOf(OCPS, i.ocp)
end

local function freqRange()
  if s.limit then return 863.0, 928.0 end
  return 902.0, 928.0
end

local function setFreq(mhz)
  local lo, hi = freqRange()
  mhz = math.floor(mhz * 1000 + 0.5) / 1000
  if mhz < lo or mhz > hi then
    say(s.limit and "863 to 928 MHz" or "902 to 928 MHz (LIMIT)", C.orange)
    buzz()
    return
  end
  if push("freq", mhz) then
    s.freq = mhz
    blip((mhz - lo) / (hi - lo))
  end
  settingChanged()
end

-- Moves `field` by `dir` through 1..n (or lo..hi) and sends value(n) as `name`.
local function change(field, lo, hi, dir, name, value)
  local n = s[field] + dir
  if n < lo or n > hi then buzz(); return end
  if field == "bw" and not capPower(n) then return end
  if name and not push(name, value and value(n) or n) then settingChanged(); return end
  s[field] = n
  blip((n - lo) / math.max(1, hi - lo))
  settingChanged()
end

local function toggle(field, name)
  if not push(name, not s[field]) then settingChanged(); return end
  s[field] = not s[field]
  toggled(s[field])
  settingChanged()
end

-- Puts all of `n` into the radio, the power first when it goes down. `s` only
-- becomes `n` once all of it is in; otherwise it says what the radio has.
local function applyAll(n)
  n.power = math.min(n.power, maxPower(n.bw))
  local ok = (n.power >= s.power or push("power", n.power))
    and push("freq", n.freq) and push("bw", BWS[n.bw]) and push("sf", n.sf) and push("cr", n.cr)
    and push("sync", SYNCS[n.sync]) and push("preamble", PREAMBLES[n.pre]) and push("crc", n.crc)
    and push("iq", n.iq) and push("boost", n.boost) and push("ldro", LDRO_CODE[n.ldro])
    and push("power", n.power) and push("ocp", OCPS[n.ocp])
  if ok then s = n else resync() end
  settingChanged()
  return ok
end

local function preset(dir)
  local n = copy(s)
  n.preset = (s.preset - 1 + dir) % #PRESETS + 1
  for k, v in pairs(PRESETS[n.preset]) do if k ~= "name" then n[k] = v end end
  n.iq, n.crc, n.ldro = false, true, 1
  if applyAll(n) then
    say("preset " .. PRESETS[s.preset].name)
    beep(1000, 60)
  end
end

local function changePower(dir)
  local n = s.power + dir
  if n < -9 or n > MAX_DBM then buzz(); return end
  if n > maxPower(s.bw) then
    say("more needs 500 kHz", C.orange)
    buzz()
    return
  end
  if push("power", n) then s.power = n; blip((n + 9) / (MAX_DBM + 9)) end
  settingChanged()
end

local function toggleLimit()
  if s.limit then -- off only once the radio is back inside
    if s.freq < 902 then
      if not push("freq", 915.0) then return end
      s.freq = 915.0
    end
    s.limit = false
  else
    s.limit = true
    say("RX from 863 MHz", C.orange)
  end
  toggled(s.limit)
  settingChanged()
end

local function listen()
  local ok, err = lora.receive()
  if not ok then say(tostring(err), C.red) end
end

local function startRadio()
  armed, sending, noSwitch = false, nil, false
  local ok, err = lora.start()
  on, why = ok and true or false, tostring(err or "")
  if not on then return false end
  info = lora.info()
  if applyAll(copy(s)) then listen() end
  return on
end

local function resetAll()
  local snd = s.sound
  s = copy(D)
  s.sound = snd
  pkts, pktN = {}, 0
  if startRadio() then say("reset") end
  settingChanged()
  beep(500, 80)
end

-- log -----------------------------------------------------------------------------

local function hex(data, max)
  local out = {}
  for i = 1, math.min(#data, max or #data) do out[i] = string.format("%02X", data:byte(i)) end
  return table.concat(out)
end

local function batteryAvg()
  if #mvRing == 0 then return nil end
  local sum = 0
  for _, v in ipairs(mvRing) do sum = sum + v end
  return sum / #mvRing
end

local function drain() -- mV per minute since the last change, nil for its first minute
  if #mvHist < 7 then return nil end
  return (mvHist[#mvHist] - mvHist[1]) / ((#mvHist - 1) * 10 / 60)
end

local function sinceS() return (sys.millis() - changedAt) // 1000 end

-- True once the row is on the card.
local function writeRow(why_, p, sent)
  logAt = sys.millis() + LOG_EVERY_MS
  if not storage.exists(logName) then
    local ok = storage.write(logName, "boot,uptime_ms,utc,why,bat_mv,drain_mv_min,since_s,freq_mhz,bw_khz,sf,cr,sync,"
      .. "preamble,crc,iq,boost,ldro,power_dbm,ocp_ma,limit,armed,floor_dbm,peak_dbm,mode,errors,"
      .. "preambles,headers,header_errors,crc_errors,packets,dropped,sent,"
      .. "len,pkt_rssi,pkt_snr,pkt_signal,pkt_freq_err_hz,pkt_crc_ok,data_hex\n")
    if not ok then say("log: SD card error", C.red); return false end
  end
  local function f(fmt, v) return v and string.format(fmt, v) or "" end
  local function b(v) return v and 1 or 0 end
  local x = st or {}
  local fields = {
    sys.boot or 0, sys.millis(), sys.utc and sys.utc() or "", why_, f("%.0f", batteryAvg()), f("%.2f", drain()),
    sinceS(), f("%.3f", s.freq), BWS[s.bw], s.sf, s.cr, string.format("0x%02X", SYNCS[s.sync]), PREAMBLES[s.pre],
    b(s.crc), b(s.iq), b(s.boost), LDROS[s.ldro], s.power, OCPS[s.ocp], b(s.limit), b(armed),
    f("%.1f", floorDbm), f("%.1f", peakDbm), x.mode or "", x.errors or "",
    x.preambles or "", x.headers or "", x.header_errors or "", x.crc_errors or "", x.packets or "",
    x.dropped or "", x.sent or "",
  }
  if p then
    for _, v in ipairs({ p.len, f("%.1f", p.rssi), f("%.2f", p.snr), f("%.1f", p.signal), f("%.0f", p.fe),
      b(p.ok), hex(p.data) }) do fields[#fields + 1] = v end
  elseif sent then
    for _, v in ipairs({ #sent, "", "", "", "", "", hex(sent) }) do fields[#fields + 1] = v end
  else
    for _ = 1, 7 do fields[#fields + 1] = "" end
  end
  for k, v in ipairs(fields) do fields[k] = tostring(v) end
  if not storage.append(logName, table.concat(fields, ",") .. "\n") then
    say("log: SD card error", C.red)
    return false
  end
  rows = rows + 1
  return true
end

-- sending -------------------------------------------------------------------------

local function answer(yes)
  local was = asking
  asking = false
  if not yes then say("not armed"); return end
  if was == "switch" then noSwitch = true end
  local ok, err = lora.arm(true, noSwitch)
  armed = ok and true or false
  if armed then say("armed: s sends", C.orange)
  elseif err == "no antenna switch" then asking = "switch"; beep(400, 120); return
  else say(tostring(err), C.red) end
  toggled(armed)
end

local function toggleArm()
  if armed then
    lora.arm(false)
    armed = false
    say("transmitting off")
    toggled(false)
  else
    asking = "antenna"
    beep(700, 60)
  end
end

local function testText() return string.format("LoRa Lab %d", sentN + 1) end

local function send()
  if not armed then say("press a to arm first", C.orange); buzz(); return end
  if sending then return end
  if not maySend() then say("RX only here", C.orange); buzz(); return end
  local text, x = testText(), lora.status()
  local ms, err = lora.send(text)
  if not ms then say("send: " .. tostring(err), C.red); buzz(); return end
  sentN = sentN + 1
  sending = { text = text, ms = ms, sent = x.sent, errors = x.send_errors }
  say(string.format("sending %d B, %.0f ms", #text, ms), C.orange)
end

-- Says how the packet on the air ended, once the radio knows.
local function checkSent()
  if not sending then return end
  local x = lora.status()
  local ok = x.sent > sending.sent
  if not ok and x.send_errors == sending.errors then return end
  local p = sending
  sending, st = nil, x
  if ok then
    say(string.format("sent %d B, %.0f ms", #p.text, p.ms), C.green)
    beep(1200, 40)
  else
    say("send failed: no TX done", C.red)
    buzz()
  end
  writeRow(ok and "tx" or "tx_failed", nil, p.text)
end

-- readings ------------------------------------------------------------------------

local function takePackets()
  for _ = 1, 4 do
    local data, m = lora.packet()
    if not data then return end
    pktN = pktN + 1
    local p = { n = pktN, t = m.ms, len = #data, rssi = m.rssi, snr = m.snr, signal = m.signal,
      fe = m.freq_error, ok = m.crc_ok, data = data }
    table.insert(pkts, 1, p)
    pkts[5] = nil
    beep(p.ok and 1500 or 400, 30)
    writeRow("rx", p)
  end
end

local function readSignal()
  local v, err = lora.rssi()
  if not v then
    if err == "not receiving" then listen() end -- left idle by a scan or a failed change
    return
  end
  rssi = v
  ringAt = ringAt % N + 1
  ring[ringAt] = v
  ringN = math.min(N, ringN + 1)
  if not peakDbm or v > peakDbm then peakDbm = v end
  if ringN >= FLOOR_N and ringAt % 8 == 0 then
    local sum = 0
    for k = 0, FLOOR_N - 1 do sum = sum + ring[(ringAt - k - 1) % N + 1] end
    floorDbm = sum / FLOOR_N
  end
end

-- Listens at steps no wider than the bandwidth, so nothing between two bars is
-- missed; a bar is the strongest of its steps. About 30 ms a frame.
local function sweepSome()
  local per = math.max(1, math.ceil(SCAN_STEP * 1000 / BWS[s.bw]))
  local sub = SCAN_STEP / per
  local n = math.max(1, math.min(32, 30000 // (DWELLS[s.dwell] + 150), SCAN_N * per - scanAt))
  local r, err = lora.sweep(SCAN_LO - SCAN_STEP / 2 + sub * (scanAt + 0.5), sub, n, DWELLS[s.dwell])
  if not r then
    if err ~= "sending" then say("scan: " .. tostring(err), C.red) end
    return
  end
  for i, v in ipairs(r) do
    local at = scanAt + i - 1
    if at % per == 0 or not binMax or v > binMax then binMax = v end
    if at % per == per - 1 then
      local k = at // per + 1
      scan[k] = binMax
      if not hold[k] or binMax > hold[k] then hold[k] = binMax end
    end
  end
  scanAt = scanAt + n
  if scanAt >= SCAN_N * per then scanAt, sweeps, binMax = 0, sweeps + 1, nil end
end

-- The datasheet's documented registers worth watching (table 12-1).
local REGS = {
  { 0x0736, 1, "IQ" }, { 0x0740, 2, "SYNC" }, { 0x0889, 1, "TXMOD" }, { 0x08AC, 1, "RXGAIN" },
  { 0x08D8, 1, "CLAMP" }, { 0x08E7, 1, "OCP" }, { 0x0911, 2, "XTA/B" }, { 0x0920, 1, "DIO3 V" },
}

local function readRegs()
  for k, r in ipairs(REGS) do
    local b = lora.registers(r[1], r[2])
    regs[k] = b and hex(b) or "?"
  end
end

local function sample(now)
  local mv = sys.battery_mv and sys.battery_mv()
  if mv and mv > 0 and mv < 5000 then
    mvRing[mvAt] = mv
    mvAt = mvAt % 32 + 1
  end
  if now >= histAt then
    histAt = now + 10000
    local avg = batteryAvg()
    if avg then
      mvHist[#mvHist + 1] = avg
      if #mvHist > 61 then table.remove(mvHist, 1) end
    end
  end
  if now >= readAt then
    readAt = now + 500
    st = lora.status()
    armed = st.armed
  end
  if page == "raw" and now >= regsAt then
    regsAt = now + 500
    readRegs()
  end
end

-- drawing (Font0 is 6 x 8; 40 characters a line) -------------------------------------

local function text(x, y, str, color)
  screen.text(x, y, str, color, 1)
  return x + #str * 6
end

local function tag(x, y, str, bg)
  screen.rect(x, y - 1, #str * 6 + 1, 8, bg, true)
  text(x + 1, y, str, C.black)
  return x + #str * 6 + 1
end

local function pair(x, y, label, value, color)
  x = text(x, y, label, C.lgrey)
  return text(x + 6, y, value, color or C.white) + 8
end

local TITLES = { set = "SET", rx = "RX", scan = "SCAN", raw = "RAW" }

local function header(now)
  screen.rect(0, 0, 240, 10, C.navy, true)
  local x = text(2, 1, "LoRa", C.white)
  x = text(x + 6, 1, TITLES[page], C.yellow)
  if armed then x = tag(x + 6, 2, "TX ARMED", C.orange) end
  local right, color = msg, msgColor
  if now >= msgUntil then
    right, color = string.format("%.3f SF%d %gk", s.freq, s.sf, BWS[s.bw]), C.white
  end
  text(240 - 2 - 6 * #right, 1, right, color)
end

local function footer()
  screen.rect(0, 125, 240, 10, C.darkred, true)
  local x = tag(2, 127, "DEL", C.red)
  x = text(x + 3, 127, "reset", C.white)
  local keys
  if page == "set" then keys = { { "\24\25", "pick" }, { "\27\26", "set" }, { "ENT", "log" }, { "TAB", "page" } }
  elseif page == "scan" then keys = { { "\27\26", "mark" }, { "g", "tune" }, { "TAB", "page" } }
  else keys = { { "a", "arm" }, { "s", "send" }, { "ENT", "log" }, { "TAB", "page" } } end
  for _, kv in ipairs(keys) do
    x = tag(x + 4, 127, kv[1], C.yellow)
    x = text(x + 3, 127, kv[2], C.white)
  end
end

local function onOff(v) return v and "on" or "off" end

-- The rows of the SET page: { keys, label, value, changed, note, bad }.
local function rowsNow()
  local rxOnly = not maySend()
  local symMs = (1 << s.sf) / BWS[s.bw]
  return {
    { "p", "PRESET", PRESETS[s.preset].name, s.preset ~= 1, "sets rows below" },
    { "1/q", "FREQ", string.format("%.3f", s.freq), s.freq ~= D.freq, rxOnly and "RX ONLY" or "MHz", rxOnly },
    { "f", "STEP", string.format("%g", STEPS[s.step] * 1000), s.step ~= D.step, "kHz" },
    { "2/w", "BANDW", string.format("%g", BWS[s.bw]), s.bw ~= D.bw, "kHz" },
    { "3/e", "SF", tostring(s.sf), s.sf ~= D.sf, string.format("%.2f ms/symbol", symMs) },
    { "4/r", "CODING", "4/" .. s.cr, s.cr ~= D.cr, nil },
    { "5/t", "SYNC", string.format("0x%02X", SYNCS[s.sync]), s.sync ~= D.sync, SYNC_NAMES[s.sync] },
    { "6/y", "PREAMB", tostring(PREAMBLES[s.pre]), s.pre ~= D.pre, "symbols" },
    { "c", "CRC", onOff(s.crc), s.crc ~= D.crc, "on what we send" },
    { "i", "INV IQ", onOff(s.iq), s.iq ~= D.iq, "LoRaWAN downlink" },
    { "b", "BOOST", onOff(s.boost), s.boost ~= D.boost, "receiver gain" },
    { "o", "LDRO", LDROS[s.ldro], s.ldro ~= D.ldro, "low data rate" },
    { "7/u", "POWER", s.power .. " dBm", s.power ~= D.power, BWS[s.bw] < 500 and "-7 max here" or "send power" },
    { "8/j", "OCP", OCPS[s.ocp] .. " mA", s.ocp ~= D.ocp, "current limit" },
    { "9/h", "DWELL", string.format("%g ms", DWELLS[s.dwell] / 1000), s.dwell ~= D.dwell, "per SCAN step" },
    { "a", "ARM TX", armed and "ARMED" or "off", armed, "asks: antenna on?" },
    { "l", "LIMIT", s.limit and "ON" or "off", s.limit, "listen from 863" },
    { "k", "SOUND", onOff(s.sound), not s.sound, "key beeps" },
  }
end

local VISIBLE = 10

local function drawSet()
  local list = rowsNow()
  local first = math.max(1, math.min(cursor - VISIBLE // 2, #list - VISIBLE + 1))
  for n = 0, VISIBLE - 1 do
    local idx = first + n
    local r = list[idx]
    local y = 12 + n * 10
    local sel = idx == cursor
    if sel then screen.rect(0, y - 1, 240, 9, C.dim, true) end
    text(2, y, r[1], C.yellow)
    text(26, y, r[2], sel and C.white or C.lgrey)
    text(68, y, r[3], r[4] and C.orange or C.white)
    if r[5] then text(134, y, r[5], r[6] and C.red or (sel and C.lgrey or C.grey)) end
  end
  local h = 100 * VISIBLE // #list
  screen.rect(238, 11 + (100 - h) * (first - 1) // math.max(1, #list - VISIBLE), 2, h, C.grey, true)
  screen.rect(0, 111, 240, 1, C.dim, true)
  local dr = drain()
  local x = pair(2, 114, "NOW", rssi and string.format("%.0fdBm", rssi) or "-", C.cyan)
  x = pair(x, 114, "AIR", string.format("%.0fms", lora.airtime(#testText())))
  pair(x, 114, "DRAIN", dr and string.format("%.1fmV/m", dr) or "1 min..")
end

local GX, GY, GW, GH = 0, 33, N, 42 -- the signal graph
local TOP_DBM, BOT_DBM = -40, -130

local function yOf(dbm, y, h)
  local f = (TOP_DBM - math.max(BOT_DBM, math.min(TOP_DBM, dbm))) / (TOP_DBM - BOT_DBM)
  return y + math.floor(f * (h - 1) + 0.5)
end

local function drawRx()
  screen.text(2, 13, rssi and string.format("%.1f", rssi) or "--", C.cyan, 2)
  text(80, 20, "dBm", C.grey)
  text(108, 12, "FLOOR " .. (floorDbm and string.format("%.1f", floorDbm) or "..."), C.white)
  text(108, 21, "PEAK  " .. (peakDbm and string.format("%.1f", peakDbm) or "..."), C.white)
  screen.rect(GX, GY, GW, GH, C.dim, false)
  local prev
  for k = ringN - 1, 0, -1 do
    local x = GX + GW - 1 - k
    local y = yOf(ring[(ringAt - k - 1) % N + 1], GY, GH)
    if prev then screen.line(x - 1, prev, x, y, C.green) end
    prev = y
  end
  text(GX + 2, GY + 2, tostring(TOP_DBM), C.grey)
  text(GX + 2, GY + GH - 9, tostring(BOT_DBM), C.grey)
  local x = st or {}
  local names = { { "PREAMB", x.preambles }, { "HEADER", x.headers }, { "HDR ERR", x.header_errors },
    { "CRC ERR", x.crc_errors }, { "PACKETS", x.packets }, { "SENT", x.sent } }
  for k, v in ipairs(names) do
    local y = 20 + k * 8
    text(156, y + 2, v[1], C.lgrey)
    local n = tostring(v[2] or 0)
    text(238 - 6 * #n, y + 2, n, (k == 3 or k == 4) and (v[2] or 0) > 0 and C.red or C.white)
  end
  local p = pkts[1]
  if not p then
    text(2, 85, "no packets yet: the sender must use the", C.grey)
    text(2, 94, "same FREQ, BANDW, SF, SYNC and INV IQ", C.grey)
    return
  end
  for k = 1, math.min(2, #pkts) do
    local q = pkts[k]
    local age = (sys.millis() - q.t) // 1000
    text(2, 69 + k * 9, string.format("#%d %.0fdBm %.1fdB %+.0fHz %dB %ds", q.n, q.rssi, q.snr, q.fe, q.len, age),
      not q.ok and C.red or (k == 1 and C.white or C.grey))
  end
  text(2, 98, hex(p.data, 19), C.cyan)
  text(2, 107, (p.data:sub(1, 39):gsub("[^\32-\126]", ".")), C.yellow)
  if not p.ok then text(2, 116, "CRC error: the data is damaged", C.red) end
end

local SX, SY, SH = 22, 14, 88 -- the scan: 4 px a step

local function drawScan()
  for dbm = -120, -60, 20 do
    local y = yOf(dbm, SY, SH)
    screen.rect(SX, y, SCAN_N * 4, 1, C.navy, true)
    text(0, y - 3, tostring(-dbm), C.grey)
  end
  for k = 1, SCAN_N do
    local x = SX + (k - 1) * 4
    if scan[k] then
      local y = yOf(scan[k], SY, SH)
      screen.rect(x, y, 3, SY + SH - y, k == mark and C.yellow or C.green, true)
      screen.rect(x, yOf(hold[k], SY, SH), 3, 1, C.red, true)
    end
    if k == mark then screen.rect(x + 1, SY - 2, 1, SH + 2, C.dim, true) end
  end
  for _, m in ipairs({ 902, 908, 915, 921, 928 }) do
    local x = SX + math.floor((m - SCAN_LO) / SCAN_STEP) * 4
    text(math.min(221, math.max(SX, x - 8)), SY + SH + 2, tostring(m), C.grey)
  end
  local x = text(2, 115, string.format("%.1f", SCAN_LO + SCAN_STEP * (mark - 1)), C.yellow)
  x = text(x + 6, 115, scan[mark] and string.format("%.0fdBm", scan[mark]) or "...", C.white)
  x = text(x + 6, 115, hold[mark] and string.format("max %.0f", hold[mark]) or "", C.red)
  local r = string.format("%gkHz %d sweeps", BWS[s.bw], sweeps)
  text(238 - 6 * #r, 115, r, C.lgrey)
end

local ERRORS = { [0] = "RC64k", "RC13M", "PLL cal", "ADC cal", "IMG cal", "XOSC", "PLL lock", [8] = "PA ramp" }

local function drawRaw()
  local x = st or {}
  local i = info or {}
  text(2, 13, (i.module or "?") .. "  " .. (i.version or ""):gsub("%z.*", ""), C.white)
  local e = {}
  for b = 0, 8 do
    if ERRORS[b] and (x.errors or 0) & (1 << b) ~= 0 then e[#e + 1] = ERRORS[b] end
  end
  local nx = pair(2, 24, "STATUS", string.format("0x%02X", x.raw or 0), C.cyan)
  nx = pair(nx, 24, "CHIP", x.chip_mode or "?")
  pair(nx, 24, "WANT", x.mode or "?")
  pair(2, 34, "ERRORS", #e > 0 and table.concat(e, " ") or string.format("0x%04X none", x.errors or 0),
    #e > 0 and C.red or C.white)
  for k, r in ipairs(REGS) do
    local col, row = (k - 1) % 2, (k - 1) // 2
    local rx = 2 + col * 120
    local ry = 47 + row * 10
    rx = text(rx, ry, string.format("%04X", r[1]), C.grey)
    rx = text(rx + 6, ry, r[3], C.lgrey)
    text(rx + 6, ry, regs[k] or "..", C.cyan)
  end
  pair(2, 91, "LDRO now", onOff((lora.info() or {}).ldro_on))
  local dr = drain()
  nx = pair(2, 101, "BATTERY", batteryAvg() and string.format("%.0fmV", batteryAvg()) or "--")
  pair(nx, 101, "DRAIN", dr and string.format("%.2f mV/min", dr) or "wait 1 min")
  nx = pair(2, 111, "DROPPED", tostring(x.dropped or 0))
  nx = pair(nx, 111, "SEND ERR", tostring(x.send_errors or 0))
  pair(nx, 111, "LOG", rows .. " rows")
end

local HELP = {
  "Tab: SET / RX / SCAN / RAW / HELP",
  "Letters work on every page.",
  "p preset  1q freq  f step  2w bandwidth",
  "3e SF  4r coding  5t sync  6y preamble",
  "c CRC  i inv IQ  b boost  o LDRO",
  "7u power  8j current limit  9h dwell",
  "SCAN: \27\26 marker, g tunes to it",
  "a arm, then s sends one test packet.",
  "NEVER send without the antenna on.",
  "Under 500 kHz: -7 dBm at most (US)",
  "k beeps  Enter log row  Del reset",
  "Fn+Esc leaves; the radio sleeps.",
}

local function drawHelp()
  for k, line in ipairs(HELP) do
    text(4, 6 + (k - 1) * 10, line, k == 1 and C.yellow or (k == 9 and C.orange or C.white))
  end
end

local function drawAsk()
  screen.rect(0, 0, 240, 135, C.darkred, true)
  if asking == "switch" then
    screen.text(12, 12, "No antenna switch", C.white, 2)
    text(12, 42, "The antenna switch didn't answer.", C.white)
    text(12, 52, "Right for the old Cap LoRa868: it has", C.white)
    text(12, 62, "none. On a Cap LoRa-1262, sending now", C.white)
    text(12, 72, "could damage it: say no.", C.white)
    local x = tag(12, 104, "y", C.green)
    x = text(x + 4, 104, "it is a LoRa868", C.white)
    x = tag(x + 12, 104, "any other key", C.yellow)
    text(x + 4, 104, "no", C.white)
    return
  end
  screen.text(18, 12, "Is the antenna on?", C.white, 2)
  text(12, 42, "Sending without it can damage the", C.white)
  text(12, 52, "radio for good (M5Stack's warning).", C.white)
  text(12, 68, string.format("%.3f MHz, %g kHz, %d dBm", s.freq, BWS[s.bw], s.power), C.yellow)
  text(12, 78, "You are responsible for local rules.", C.white)
  local x = tag(12, 104, "y", C.green)
  x = text(x + 4, 104, "yes, arm it", C.white)
  x = tag(x + 18, 104, "any other key", C.yellow)
  text(x + 4, 104, "no", C.white)
end

local function drawOff()
  screen.text(18, 14, "No LoRa radio", C.red, 2)
  text(12, 42, why, C.orange)
  text(12, 58, "Switch the Cardputer off, plug in the", C.white)
  text(12, 68, "Cap LoRa-1262 with its antenna on, and", C.white)
  text(12, 78, "switch it on again.", C.white)
  local x = tag(12, 104, "DEL", C.red)
  text(x + 4, 104, "try again", C.white)
end

local function drawScreen(now)
  screen.clear(C.black)
  if not on then drawOff(); return end
  if asking then drawAsk(); return end
  if page == "help" then drawHelp(); return end
  header(now)
  if page == "set" then drawSet()
  elseif page == "rx" then drawRx()
  elseif page == "scan" then drawScan()
  else drawRaw() end
  footer()
end

-- keys ----------------------------------------------------------------------------

-- The rows of the SET page, in order: what left (-1) and right (+1) do.
local ITEMS = {
  preset,
  function(d) setFreq(s.freq + d * STEPS[s.step]) end,
  function(d) s.step = (s.step - 1 + d) % #STEPS + 1; blip(s.step / #STEPS) end,
  function(d) change("bw", 1, #BWS, d, "bw", function(n) return BWS[n] end) end,
  function(d) change("sf", 5, 12, d, "sf") end,
  function(d) change("cr", 5, 8, d, "cr") end,
  function(d) change("sync", 1, #SYNCS, d, "sync", function(n) return SYNCS[n] end) end,
  function(d) change("pre", 1, #PREAMBLES, d, "preamble", function(n) return PREAMBLES[n] end) end,
  function() toggle("crc", "crc") end,
  function() toggle("iq", "iq") end,
  function() toggle("boost", "boost") end,
  function(d)
    local n = (s.ldro - 1 + d) % #LDROS + 1
    if push("ldro", LDRO_CODE[n]) then s.ldro = n; blip(n / #LDROS) end
    settingChanged()
  end,
  changePower,
  function(d) change("ocp", 1, #OCPS, d, "ocp", function(n) return OCPS[n] end) end,
  function(d) change("dwell", 1, #DWELLS, d) end,
  toggleArm,
  toggleLimit,
  function() s.sound = not s.sound; sound.tone(s.sound and 900 or 600, 60) end,
}

-- shortcut -> { row, direction }
local SHORTCUTS = {
  p = { 1, 1 }, ["1"] = { 2, 1 }, q = { 2, -1 }, f = { 3, 1 }, ["2"] = { 4, 1 }, w = { 4, -1 },
  ["3"] = { 5, 1 }, e = { 5, -1 }, ["4"] = { 6, 1 }, r = { 6, -1 }, ["5"] = { 7, 1 }, t = { 7, -1 },
  ["6"] = { 8, 1 }, y = { 8, -1 }, c = { 9, 1 }, i = { 10, 1 }, b = { 11, 1 }, o = { 12, 1 },
  ["7"] = { 13, 1 }, u = { 13, -1 }, ["8"] = { 14, 1 }, j = { 14, -1 }, ["9"] = { 15, 1 }, h = { 15, -1 },
  a = { 16, 1 }, l = { 17, 1 }, k = { 18, 1 },
}

-- Arrow keys arrive as k.up.. with Fn, or as the plain ; . , / characters.
local ARROWS = { [";"] = "up", ["."] = "down", [","] = "left", ["/"] = "right" }

local function nextPage()
  page = PAGES[page] -- a scan leaves the radio idle; readSignal() listens again
  regsAt = 0
  beep(700, 15)
end

-- lifecycle -----------------------------------------------------------------------

function on_start()
  s = copy(D)
  screen.buffered(true)
  if not lora then
    screen.clear(C.black)
    text(4, 60, "LoRa Lab needs firmware 0.21 or newer", C.white)
    screen.show()
    return
  end
  startRadio()
  settingChanged()
  logAt = sys.millis() + LOG_EVERY_MS
end

function on_key(k)
  if not lora then return end
  drawAt = 0 -- show the change at once
  local c = k.char and k.char:lower()
  if not on then
    if k.backspace or k.delete then resetAll() end
    return
  end
  if asking then answer(c == "y"); return end
  if k.backspace or k.delete then
    resetAll()
  elseif k.tab then
    nextPage()
  elseif k.enter then
    if writeRow("mark") then
      say("log row " .. rows .. " written")
      beep(880, 200)
    else
      buzz()
    end
  else
    local arrow = k.up and "up" or k.down and "down" or k.left and "left" or k.right and "right"
      or (c and ARROWS[c])
    if page == "help" then page = "set" end
    if arrow and page == "scan" then
      if arrow == "left" or arrow == "right" then
        mark = (mark - 1 + (arrow == "right" and 1 or -1)) % SCAN_N + 1
        blip(mark / SCAN_N)
      end
    elseif arrow == "up" or arrow == "down" then
      cursor = (cursor - 1 + (arrow == "up" and -1 or 1)) % #ITEMS + 1
      beep(700 + 30 * cursor, 15)
    elseif arrow then
      ITEMS[cursor](arrow == "right" and 1 or -1)
    elseif c == "s" then
      send()
    elseif c == "g" and page == "scan" then
      setFreq(SCAN_LO + SCAN_STEP * (mark - 1))
      say(string.format("tuned to %.1f MHz", s.freq))
    elseif c and SHORTCUTS[c] then
      cursor = SHORTCUTS[c][1]
      ITEMS[cursor](SHORTCUTS[c][2])
    end
  end
end

function on_frame()
  if not lora then return end
  local now = sys.millis()
  if on then
    if page == "scan" and not asking then
      sweepSome()
    else
      readSignal()
    end
    checkSent()
    takePackets()
    sample(now)
    if now >= logAt then writeRow("auto") end
  end
  -- RX and SCAN redraw every frame (they move); the rest four times a second.
  if page == "rx" or page == "scan" or now >= drawAt then
    drawScreen(now)
    screen.show()
    drawAt = now + 250
  end
end
