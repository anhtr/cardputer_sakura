-- Wi-Fi Lab
-- version: 0.1
-- category: hardware
-- network: https
-- Change the Wi-Fi radio settings by hand and see what each does to signal,
-- speed and battery drain (issue #52, ADR 0034).
--
-- Arrow keys (with or without Fn): up/down pick a row, left/right change it
-- (or run it, on the three test rows). The letter keys below are shortcuts
-- that do the same and move the cursor to their row.
-- Keys (each one beeps):
--   o      radio off / on
--   1 / q  transmit power up / down: 2 .. 20 dBm; 21 dBm needs the limit
--          break (l): above 20 dBm is over the EU limit for 2.4 GHz
--   2 / w  power save: none, min (modem sleep, the firmware's), max
--   3 / e  listen interval (beacons, for max power save): 1 .. 10; 20, 50
--          and 100 need the limit break (the router may drop the device)
--   4 / r  protocol: b, bg, bgn      5 / t  bandwidth: 20 or 40 MHz
--          (the listen interval, protocol and bandwidth rejoin the network)
--   d      load: idle, or download 64 KB over and over
--   s      scan (Tab shows the list)
--   p      ping the router 20 times, one per frame: loss, average, jitter
--          and the first ping (slow when power save let the radio sleep);
--          then time a connection to github.com
--   g      speed: download 256 KB of the latest firmware.bin from this
--          repo's releases
--   l      limit break     m  key beeps on/off
--   Del    reset everything (the radio restarts)   Enter  write a log row
--   Tab    the link (drops, rejoin time, ping details) and the networks
--          found, then help
-- The drain resets when a setting changes, so it reads "since the change".
-- Log rows (Enter, and every 60 s) go to log_b<boot>.csv in the app's data
-- folder. Nothing is saved: leaving the app (Fn+`) restarts the radio with
-- the firmware's own settings.

local C = {
  white = screen.WHITE, black = screen.BLACK, navy = screen.NAVY,
  yellow = screen.rgb(255, 255, 0), red = screen.rgb(255, 0, 0), orange = screen.rgb(255, 165, 0),
  grey = screen.rgb(128, 128, 128), lgrey = screen.rgb(170, 170, 170), green = screen.rgb(64, 224, 96),
  darkred = screen.rgb(72, 16, 16), dim = screen.rgb(73, 73, 85), cyan = screen.rgb(0, 255, 255), -- dim: grey in the 8-bit buffer
}

local TXS = { 2, 5, 8, 11, 13, 15, 17, 18.5, 19.5, 20, 21 } -- dBm
local SAFE_TX = 10                                          -- 20 dBm: higher needs the limit break
local PSS = { "none", "min", "max" }
local LISTENS = { 1, 2, 3, 5, 10, 20, 50, 100 }             -- beacons
local SAFE_LISTEN = 5                                       -- 10: longer needs the limit break
local PROTOS = { "b", "bg", "bgn" }
local BWS = { 20, 40 }
local SPEED_URL = "https://github.com/anhtr/cardputer_sakura/releases/latest/download/firmware.bin"
local SPEED_BYTES = 256 * 1024
local LOAD_BYTES = 64 * 1024
local TCP_HOST = "github.com"
local PING_COUNT = 20
local LOG_EVERY_MS = 60000

-- The defaults are what the firmware set (read in on_start), so Del and the
-- orange "changed" marks compare with them.
local D = { tx = 10, ps = 2, listen = 3, proto = 3, bw = 1, load = "idle", limit = false, sound = true }
local s = {}
local page = "main"          -- main, nets, help
local cursor = 1             -- the row the arrow keys work on (ITEMS below)
local msg, msgColor, msgUntil = "", C.white, 0

-- readings
local mvRing, mvAt = {}, 1   -- the last 32 good battery readings
local mvHist, histAt = {}, 0 -- one average every 10 s, the last 10 minutes
local changedAt = 0          -- the last setting change (the drain starts again)
local temp, info = nil, nil
local nets, scanning = nil, false
local ping, dnsMs, tcpMs = nil, nil, nil -- ping: the last burst's summary (pingSummary)
local burst = nil            -- the burst running: { times = {ms or false, ...} }
local speed = nil            -- { kbps, head_ms, bytes }
local loadN, loadBytes, loadMs, loadAt = 0, 0, 0, 0
local keyCount = 0
-- The signal over each log row's window, read once a second: the radio-on
-- seconds, the seconds with a link, and the RSSI over those.
local win = { on = 0, up = 0, sum = 0, lo = nil, hi = nil }
local rows, logAt, readAt = 0, 0, 0
local logName = "log_b" .. tostring(sys.boot or 0) .. ".csv"
local drawAt = 0

local function copy(t)
  local r = {}
  for k, v in pairs(t) do r[k] = v end
  return r
end

local function indexOf(list, v)
  for k, x in ipairs(list) do if x == v then return k end end
end

-- The step nearest to `v`.
local function nearest(list, v)
  local best, bestD = 1, math.huge
  for k, x in ipairs(list) do
    if math.abs(x - v) < bestD then best, bestD = k, math.abs(x - v) end
  end
  return best
end

-- sound ---------------------------------------------------------------------------

local function beep(freq, ms) if s.sound then sound.tone(freq, ms or 30) end end
local function blip(frac) beep(300 + math.floor(1500 * math.max(0, math.min(1, frac))), 25) end
local function buzz() beep(160, 120) end
local function toggled(on) beep(on and 900 or 600, 60) end

-- settings ------------------------------------------------------------------------

local function settingChanged()
  changedAt = sys.millis()
  -- The drain starts again with readings taken after the change only.
  mvRing, mvAt = {}, 1
  mvHist, histAt = {}, changedAt + 5000
  loadN, loadBytes, loadMs = 0, 0, 0
end

local function say(text, color)
  msg, msgColor, msgUntil = text, color or C.white, sys.millis() + 5000
end

-- The settings as the radio has them now (after a restart, or a rejoin that
-- reset the listen interval).
local function readSettings(into)
  local i = wifi.info()
  if not i.on then return end
  if i.tx_dbm then into.tx = nearest(TXS, i.tx_dbm) end
  into.ps = indexOf(PSS, i.power_save) or into.ps
  into.listen = nearest(LISTENS, i.listen_interval or 3)
  into.proto = indexOf(PROTOS, i.protocol) or into.proto
  into.bw = indexOf(BWS, i.bandwidth) or into.bw
end

local function failed(what, err)
  say(what .. ": " .. tostring(err), C.red)
  buzz()
end

local function step(list, idx, dir)
  local n = idx + dir
  if n < 1 or n > #list then return nil end
  return n
end

local function changeTx(dir)
  local n = step(TXS, s.tx, dir)
  if not n then buzz(); return end
  if n > SAFE_TX and not s.limit then
    say("above 20 dBm needs LIMIT on", C.orange)
    buzz()
    return
  end
  local got, err = wifi.tx_power(TXS[n])
  if not got then failed("tx", err); return end
  s.tx = n
  say("tx power now " .. got .. " dBm")
  blip((n - 1) / (#TXS - 1))
  settingChanged()
end

local function changePs(dir)
  local n = step(PSS, s.ps, dir)
  if not n then buzz(); return end
  local ok, err = wifi.power_save(PSS[n])
  if not ok then failed("power save", err); return end
  s.ps = n
  blip((n - 1) / (#PSS - 1))
  settingChanged()
end

-- The listen interval, protocol and bandwidth are agreed when joining.
local function rejoin()
  local ok, err = wifi.reconnect()
  if ok then say("rejoining the network...") else failed("rejoin", err) end
end

local function changeListen(dir)
  local n = step(LISTENS, s.listen, dir)
  if not n then buzz(); return end
  if n > SAFE_LISTEN and not s.limit then
    say("over 10 beacons needs LIMIT on", C.orange)
    buzz()
    return
  end
  local ok, err = wifi.listen_interval(LISTENS[n])
  if not ok then failed("listen", err); return end
  s.listen = n
  blip((n - 1) / (#LISTENS - 1))
  rejoin()
  settingChanged()
end

local function changeProto(dir)
  local n = step(PROTOS, s.proto, dir)
  if not n then buzz(); return end
  local ok, err = wifi.protocol(PROTOS[n])
  if not ok then failed("protocol", err); return end
  s.proto = n
  blip((n - 1) / (#PROTOS - 1))
  rejoin()
  settingChanged()
end

local function changeBw(dir)
  local n = step(BWS, s.bw, dir)
  if not n then buzz(); return end
  local ok, err = wifi.bandwidth(BWS[n])
  if not ok then failed("bandwidth", err); return end
  s.bw = n
  blip((n - 1) / (#BWS - 1))
  rejoin()
  settingChanged()
end

local function toggleRadio()
  local on = not (info and info.on)
  local ok, err = wifi.radio(on)
  if not ok then failed("radio", err); return end
  toggled(on)
  -- A restarted radio has the firmware's settings again.
  local keep = { load = s.load, limit = s.limit, sound = s.sound }
  s = copy(D)
  for k, v in pairs(keep) do s[k] = v end
  nets, ping, dnsMs, tcpMs, speed, burst = nil, nil, nil, nil, nil, nil
  say(on and "radio on: joining..." or "radio off")
  info = wifi.info()
  settingChanged()
end

local function resetAll()
  wifi.default()
  local snd = s.sound
  s = copy(D)
  s.sound = snd
  page = "main"
  nets, ping, dnsMs, tcpMs, speed, burst = nil, nil, nil, nil, nil, nil
  say("reset: the radio restarts")
  info = wifi.info()
  settingChanged()
  beep(500, 80)
end

-- tests ---------------------------------------------------------------------------

local function runScan()
  local ok, err = wifi.scan()
  if not ok then failed("scan", err); return end
  scanning = true
  say("scanning...")
  beep(1200, 40)
end

local function runPing()
  if burst then return end
  burst = { times = {} }
  say("pinging the router...")
end

-- Over a finished burst: the first ping (after a quiet spell, power save may
-- have the radio asleep), then the rest: min, average, max, and jitter (the
-- average change between one ping and the next).
local function pingSummary(times)
  local r = { lost = 0, first = times[1] or nil }
  local warm, prev, jsum, jn = {}, nil, 0, 0
  for k, t in ipairs(times) do
    if not t then
      r.lost = r.lost + 1
      prev = nil
    else
      if k > 1 then -- the first is the wake-up delay, kept apart
        warm[#warm + 1] = t
        if prev then jsum, jn = jsum + math.abs(t - prev), jn + 1 end
        prev = t
      end
    end
  end
  r.loss = r.lost * 100 // #times
  if #warm > 0 then
    local sum, lo, hi = 0, math.huge, 0
    for _, t in ipairs(warm) do sum, lo, hi = sum + t, math.min(lo, t), math.max(hi, t) end
    r.avg, r.min, r.max = sum / #warm, lo, hi
  end
  if jn > 0 then r.jitter = jsum / jn end
  return r
end

-- One ping per frame, so the screen keeps moving; then the github.com timing.
local function pingStep()
  local ms = wifi.ping(nil, 1000)
  burst.times[#burst.times + 1] = ms or false
  if #burst.times < PING_COUNT then return end
  ping, burst = pingSummary(burst.times), nil
  local d, t = wifi.tcp(TCP_HOST)
  dnsMs, tcpMs = d, t
  if not d then failed("tcp", t) end
  if ping.lost == PING_COUNT then
    failed("ping", "no answers")
  else
    say(string.format("%d%% lost, avg %.1f ms", ping.loss, ping.avg or ping.first))
    beep(1200, 40)
  end
end

local function kbps(bytes, ms) return bytes / 1024 / math.max(ms, 1) * 1000 end

local function runSpeed(drawFirst)
  if drawFirst then -- the download blocks: say so first
    say("downloading 256 KB...", C.yellow)
    drawFirst()
  end
  local r, err = wifi.download(SPEED_URL, SPEED_BYTES)
  if not r then failed("speed", err); return end
  if r.status ~= 200 then failed("speed", "http " .. r.status); return end
  speed = { kbps = kbps(r.bytes, r.body_ms), head_ms = r.head_ms, bytes = r.bytes }
  say(string.format("%d KB in %d ms", r.bytes // 1024, r.body_ms))
  beep(1200, 40)
end

-- readings and the log ------------------------------------------------------------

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
    readAt = now + 1000
    temp = sys.temp and sys.temp() or nil
    local was = info and info.on
    info = wifi.info()
    if info.on then
      win.on = win.on + 1
      if info.connected and info.rssi then
        win.up, win.sum = win.up + 1, win.sum + info.rssi
        win.lo = math.min(win.lo or info.rssi, info.rssi)
        win.hi = math.max(win.hi or info.rssi, info.rssi)
      end
    end
    -- A rejoin by the firmware (another saved network, out of range) writes
    -- a fresh config: show the listen interval the radio really has.
    if info.on and info.listen_interval then s.listen = nearest(LISTENS, info.listen_interval) end
    if was ~= nil and was ~= info.on then drawAt = 0 end
  end
  if scanning then
    local list, err = wifi.scan_result()
    if list then
      nets, scanning = list, false
      say(#list .. " networks found")
      drawAt = 0
    elseif err ~= "running" then
      scanning = false
      failed("scan", err)
    end
  end
end

local function writeRow(why)
  if not storage.exists(logName) then
    storage.write(logName, "boot,uptime_ms,utc,why,bat_mv,drain_mv_min,since_s,temp_c,radio,connected,"
      .. "rssi,channel,phy,link_bw,tx_set_dbm,tx_dbm,power_save,listen,protocol,bandwidth,load,"
      .. "load_count,load_kbps,ping_first_ms,ping_avg_ms,ping_min_ms,ping_max_ms,ping_jitter_ms,"
      .. "ping_loss_pct,dns_ms,tcp_ms,speed_kbps,speed_head_ms,nets,best_rssi,drops,joins,"
      .. "last_reason,rejoin_ms,rssi_min,rssi_avg,rssi_max,link_up_pct,heap_free,keys,limit\n")
  end
  local i = info or wifi.info()
  local mv, dr = batteryAvg(), drain()
  local free = 0
  if sys.heap then free = sys.heap() end
  local function f1(v) return v and string.format("%.1f", v) or "" end
  local function f2(v) return v and string.format("%.2f", v) or "" end
  local fields = {
    sys.boot or 0, sys.millis(), sys.utc and sys.utc() or "", why,
    mv and math.floor(mv + 0.5) or "", f2(dr), sinceS(), f1(temp),
    i.on and 1 or 0, i.connected and 1 or 0, i.rssi or "", i.channel or "", i.phy or "", i.link_bw or "",
    i.on and TXS[s.tx] or "", i.tx_dbm or "", i.power_save or "", i.listen_interval or "", i.protocol or "",
    i.bandwidth or "", s.load, loadN, loadN > 0 and f1(kbps(loadBytes, loadMs)) or "",
    ping and f2(ping.first) or "", ping and f2(ping.avg) or "", ping and f2(ping.min) or "",
    ping and f2(ping.max) or "", ping and f2(ping.jitter) or "", ping and ping.loss or "",
    f1(dnsMs), f1(tcpMs), speed and f1(speed.kbps) or "", speed and speed.head_ms or "",
    nets and #nets or "", nets and nets[1] and nets[1].rssi or "",
    i.drops or "", i.joins or "", i.last_reason or "", i.rejoin_ms or "",
    win.lo or "", win.up > 0 and f1(win.sum / win.up) or "", win.hi or "",
    win.on > 0 and (win.up * 100 // win.on) or "", free, keyCount, s.limit and 1 or 0,
  }
  for k, v in ipairs(fields) do fields[k] = tostring(v) end
  storage.append(logName, table.concat(fields, ",") .. "\n")
  rows = rows + 1
  logAt = sys.millis() + LOG_EVERY_MS
  win = { on = 0, up = 0, sum = 0, lo = nil, hi = nil } -- the next row's window starts
end

-- drawing (Font0 is 6 x 8; 40 characters a line) ----------------------------------

local function text(x, y, str, color)
  screen.text(x, y, str, color, 1)
  return x + #str * 6
end

local function tag(x, y, str, bg)
  screen.rect(x, y - 1, #str * 6 + 1, 8, bg, true)
  text(x + 1, y, str, C.black)
  return x + #str * 6 + 1
end

-- The battery on the right, or for 5 s the last message (30 characters fit).
local function header(now)
  screen.rect(0, 0, 240, 10, C.navy, true)
  text(2, 1, "Wi-Fi Lab", C.white)
  local right, color = msg, msgColor
  if now >= msgUntil then
    local mv = batteryAvg()
    right, color = mv and string.format("%dmV", math.floor(mv + 0.5)) or "--mV", C.white
  end
  text(240 - 2 - 6 * #right, 1, right, color)
end

local function footer()
  screen.rect(0, 125, 240, 10, C.darkred, true)
  local x = tag(2, 127, "DEL", C.red)
  x = text(x + 3, 127, "reset", C.white)
  -- Font0 has arrows at 0x18..0x1B: up, down, right, left.
  for _, kv in ipairs({ { "\24\25", "pick" }, { "\27\26", "set" }, { "ENT", "log" }, { "TAB", "more" } }) do
    x = tag(x + 5, 127, kv[1], C.yellow)
    x = text(x + 3, 127, kv[2], C.white)
  end
end

local function row(y, key, label, value, changed, note, sel)
  if sel then screen.rect(0, y - 1, 240, 9, C.dim, true) end
  text(2, y, key, C.yellow)
  text(26, y, label, sel and C.white or C.lgrey)
  local x = text(66, y, value, changed and C.orange or C.white)
  if note then text(math.max(x + 6, 120), y, note, sel and C.lgrey or C.grey) end
end

local function mmss(sec) return string.format("%d:%02d", sec // 60, sec % 60) end

local ROW_Y, ROW_H = 12, 9  -- 11 rows, then the readings line
local STATS_Y = 114

local function rowY(n) return ROW_Y + (n - 1) * ROW_H end

local function drawMain(now)
  local i = info or wifi.info()
  local on = i.on
  local link
  if not on then link = "radio off"
  elseif not i.connected then link = "joining..."
  else link = string.format("%d dBm ch%d %s%d", i.rssi, i.channel, i.phy or "", i.link_bw or 20) end
  row(rowY(1), "o", "RADIO", on and "on" or "off", not on, link, cursor == 1)
  local off = "-"
  row(rowY(2), "1/q", "TX", on and (TXS[s.tx] .. " dBm") or off, on and s.tx ~= D.tx,
    on and i.tx_dbm and ("set " .. i.tx_dbm) or nil, cursor == 2)
  row(rowY(3), "2/w", "SAVE", on and PSS[s.ps] or off, on and s.ps ~= D.ps,
    on and (s.ps == 3 and "modem sleep, long" or s.ps == 2 and "modem sleep" or "radio always on") or nil,
    cursor == 3)
  row(rowY(4), "3/e", "LISTEN", on and (LISTENS[s.listen] .. " bcn") or off, on and s.listen ~= D.listen,
    on and (s.ps == 3 and "used by max" or "max save only") or nil, cursor == 4)
  row(rowY(5), "4/r", "PROTO", on and PROTOS[s.proto] or off, on and s.proto ~= D.proto, nil, cursor == 5)
  row(rowY(6), "5/t", "BW", on and (BWS[s.bw] .. " MHz") or off, on and s.bw ~= D.bw, nil, cursor == 6)
  row(rowY(7), "d", "LOAD", s.load, s.load ~= D.load,
    s.load == "dl" and (loadN > 0 and string.format("%d x 64K %.0f KB/s", loadN, kbps(loadBytes, loadMs))
      or "64 KB again and again") or nil, cursor == 7)
  row(rowY(8), "l", "LIMIT", s.limit and "ON" or "off", s.limit, "21 dBm, listen 20+", cursor == 8)
  local best = nets and nets[1] and string.format("best %d dBm", nets[1].rssi) or "Tab: list"
  row(rowY(9), "s", "SCAN", scanning and "..." or (nets and (#nets .. " nets") or "-"), false,
    nets and best or "every channel", cursor == 9)
  local pv, pn = "-", "router x" .. PING_COUNT
  if burst then
    pv, pn = "...", #burst.times .. "/" .. PING_COUNT
  elseif ping then
    pv = ping.avg and string.format("%.1f ms", ping.avg) or "-"
    pn = string.format("%d%% 1st %s jit %s", ping.loss, ping.first and string.format("%.0f", ping.first) or "-",
      ping.jitter and string.format("%.1f", ping.jitter) or "-")
  end
  row(rowY(10), "p", "PING", pv, ping and ping.lost > 0, pn, cursor == 10)
  row(rowY(11), "g", "SPEED", speed and string.format("%.0f KB/s", speed.kbps) or "-", false,
    speed and string.format("+%d ms to start", speed.head_ms) or "256 KB release", cursor == 11)

  screen.rect(0, STATS_Y - 3, 240, 1, C.dim, true)
  local dr = drain()
  local x = text(2, STATS_Y, "DRAIN", C.lgrey)
  x = text(x + 6, STATS_Y, dr and string.format("%.2f mV/min", dr) or "wait 1 min", C.cyan)
  x = text(x + 6, STATS_Y, mmss(sinceS()), C.grey)
  local drops = i.drops or 0
  x = text(x + 12, STATS_Y, "DROPS", C.lgrey)
  text(x + 6, STATS_Y, tostring(drops), drops > 0 and C.orange or C.white)
  local t = temp and string.format("%.1fC", temp) or "-C"
  text(238 - 6 * #t, STATS_Y, t, C.white)
end

local function ms(v, fmt) return v and string.format(fmt or "%.1f", v) or "-" end

local function drawNets()
  header(sys.millis())
  local i = info or wifi.info()
  text(2, 13, "LINK", C.yellow)
  text(32, 13, string.format("drops %d  joins %d  reason %d", i.drops or 0, i.joins or 0, i.last_reason or 0),
    C.white)
  text(32, 23, "last rejoin " .. ((i.rejoin_ms or 0) > 0 and (i.rejoin_ms .. " ms") or "-"), C.white)
  if win.up > 0 then -- since the last log row
    text(176, 23, string.format("up %d%%", win.up * 100 // math.max(1, win.on)),
      win.up < win.on and C.orange or C.white)
  end
  text(2, 33, "PING", C.yellow)
  if ping then
    text(32, 33, string.format("1st %s avg %s min %s max %s", ms(ping.first, "%.0f"), ms(ping.avg),
      ms(ping.min), ms(ping.max, "%.0f")), C.white)
    text(32, 43, string.format("jitter %s ms  lost %d/%d", ms(ping.jitter), ping.lost, PING_COUNT), C.white)
  else
    text(32, 33, "none yet: press p", C.grey)
  end
  text(2, 53, "WEB", C.yellow)
  text(32, 53, tcpMs and string.format("%s dns %s ms  tcp %s ms", TCP_HOST, ms(dnsMs, "%.0f"), ms(tcpMs, "%.0f"))
    or "-", C.white)
  text(2, 63, "RSSI", C.yellow) -- over the seconds since the last log row
  text(32, 63, win.up > 0 and string.format("min %d avg %.0f max %d over %ds", win.lo, win.sum / win.up,
    win.hi, win.on) or "-", C.white)
  screen.rect(0, 73, 240, 1, C.dim, true)
  if not nets or #nets == 0 then
    text(2, 77, scanning and "scanning..." or "no scan yet: press s", C.grey)
  else
    for k = 1, math.min(#nets, 4) do
      local n, y = nets[k], 67 + k * 10
      local name = n.ssid ~= "" and n.ssid or "(hidden)"
      local mine = info and info.ssid == n.ssid
      text(2, y, name:sub(1, 28), mine and C.green or C.white)
      text(180, y, tostring(n.rssi), C.cyan)
      text(210, y, "ch" .. n.channel, C.white)
    end
  end
end

local HELP = {
  "\24\25 pick a row, \27\26 change or run it",
  "o radio  1/q tx  2/w save  3/e listen",
  "4/r protocol  5/t bandwidth",
  "Listen, protocol, bandwidth rejoin.",
  "Listen counts only with save max.",
  "d load  l limit  m sound",
  "s scan  p ping x20  g speed (blocks)",
  "Del reset (radio restarts)",
  "Enter log row (also every 60 s).",
  "Drain restarts at each change:",
  "wait 1 min, 5+ for a good reading.",
  "Fn+Esc leaves; the radio restarts",
  "with the firmware's own settings.",
}

local function drawHelp()
  for k, line in ipairs(HELP) do text(4, 3 + (k - 1) * 10, line, k == 1 and C.yellow or C.white) end
end

local function drawScreen(now)
  screen.clear(C.black)
  if page == "help" then
    drawHelp()
  elseif page == "nets" then
    drawNets()
    footer()
  else
    header(now)
    drawMain(now)
    footer()
  end
end

local function redrawNow()
  drawScreen(sys.millis())
  screen.show()
end

-- lifecycle -----------------------------------------------------------------------

function on_start()
  screen.buffered(true)
  if not wifi then
    s = copy(D)
    screen.clear(C.black)
    text(4, 60, "Wi-Fi Lab needs firmware 0.19 or newer", C.white)
    screen.show()
    return
  end
  info = wifi.info()
  readSettings(D) -- the firmware's settings are the defaults
  s = copy(D)
  settingChanged()
  logAt = sys.millis() + LOG_EVERY_MS
end

local function toggleLoad()
  s.load = s.load == "idle" and "dl" or "idle"
  toggled(s.load == "dl")
  loadAt = 0
  settingChanged()
end

local function toggleLimit()
  s.limit = not s.limit
  toggled(s.limit)
  if not s.limit then -- back inside the safe range
    if s.tx > SAFE_TX then
      s.tx = SAFE_TX + 1
      changeTx(-1)
    end
    if s.listen > SAFE_LISTEN then
      s.listen = SAFE_LISTEN + 1
      changeListen(-1)
    end
  end
end

local function toggleSound()
  s.sound = not s.sound
  sound.tone(s.sound and 900 or 600, 60) -- always heard, so muting is noticed
end

-- The rows the arrow keys move over, in screen order. `set(dir)` is what
-- left (-1) and right (+1) do; toggles and tests ignore the direction.
local ITEMS = {
  toggleRadio, changeTx, changePs, changeListen, changeProto, changeBw, toggleLoad, toggleLimit,
  runScan, runPing, function() runSpeed(redrawNow) end,
}
local SHORTCUT_ROW = { o = 1, ["1"] = 2, q = 2, ["2"] = 3, w = 3, ["3"] = 4, e = 4, ["4"] = 5, r = 5,
  ["5"] = 6, t = 6, d = 7, l = 8, s = 9, p = 10, g = 11 }

local ACTIONS = {
  o = toggleRadio,
  ["1"] = function() changeTx(1) end, q = function() changeTx(-1) end,
  ["2"] = function() changePs(1) end, w = function() changePs(-1) end,
  ["3"] = function() changeListen(1) end, e = function() changeListen(-1) end,
  ["4"] = function() changeProto(1) end, r = function() changeProto(-1) end,
  ["5"] = function() changeBw(1) end, t = function() changeBw(-1) end,
  d = toggleLoad, l = toggleLimit, m = toggleSound,
  s = runScan, p = runPing, g = function() runSpeed(redrawNow) end,
}

local function moveCursor(dir)
  cursor = (cursor - 1 + dir) % #ITEMS + 1
  beep(700 + 50 * cursor, 15)
end

-- Arrow keys arrive as k.up.. with Fn, or as the plain ; . , / characters.
local ARROWS = { [";"] = "up", ["."] = "down", [","] = "left", ["/"] = "right" }
local NEXT_PAGE = { main = "nets", nets = "help", help = "main" }

function on_key(k)
  if not wifi then return end
  keyCount = keyCount + 1
  local c = k.char
  if k.backspace or k.delete then
    resetAll()
  elseif k.tab then
    page = NEXT_PAGE[page]
  elseif k.enter then
    writeRow("mark")
    say("log row " .. rows .. " written")
    beep(880, 200)
  else
    local arrow = k.up and "up" or k.down and "down" or k.left and "left" or k.right and "right"
      or (c and ARROWS[c])
    page = "main" -- any key goes back to the settings, and still does its job
    if arrow == "up" then
      moveCursor(-1)
    elseif arrow == "down" then
      moveCursor(1)
    elseif arrow then
      ITEMS[cursor](arrow == "right" and 1 or -1)
    elseif c then
      local base = c:lower()
      local a = ACTIONS[base]
      if a then
        a()
        cursor = SHORTCUT_ROW[base] or cursor
      end
    end
  end
  drawAt = 0 -- show the change at once
end

function on_frame(dt)
  if not wifi then return end
  local now = sys.millis()
  sample(now)
  if now >= logAt then writeRow("auto") end
  -- Load: one 64 KB download about every 2 s, while connected.
  if burst then pingStep() end
  if s.load == "dl" and not burst and now >= loadAt and info and info.connected then
    local r = wifi.download(SPEED_URL, LOAD_BYTES)
    if r and r.status == 200 then
      loadN, loadBytes, loadMs = loadN + 1, loadBytes + r.bytes, loadMs + r.body_ms
    end
    loadAt = sys.millis() + 2000
    drawAt = 0
  end
  if burst then drawAt = 0 end -- show the count going up
  if now >= drawAt then
    drawScreen(now)
    screen.show()
    drawAt = now + 1000
  end
end
