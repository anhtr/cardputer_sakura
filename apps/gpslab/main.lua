-- GPS Lab
-- version: 0.2
-- category: hardware
-- Try the GPS receiver on M5Stack's Cap LoRa-1262 (AT6668) by hand: its
-- settings on keys, the position and how good it is, every satellite's signal, how
-- far a still position wanders, and the raw messages (ADR 0039).
--
-- Tab switches pages: SET (the settings), FIX (position, speed, time), SKY (the
-- satellites), DRIFT (the scatter of the position), RAW (what the receiver
-- sends), HELP. On SET, up/down pick a row and left/right change it (Fn or the
-- plain ; . , / keys). The letter keys are shortcuts that work on every page
-- and move the cursor to their row:
--   g      GPS on/off                e      Galileo on/off
--   w      WAAS corrections          1 / q  fixes per second
--   m      motion (what the receiver expects)
--   3 / d  2D or 3D fixes            4 / r  weakest signal used
--   5 / t  lowest elevation used     6 / y  fewest satellites for a fix
--   v      satellite list (GSV) rate n      accuracy estimate (GST) on/off
--   o      other sentences on RAW    p      positions in the log
--   u      km/h or mph               k      key beeps
--   a      orbit data over Wi-Fi (ADR 0040), from the next time the app opens
--   h      hot start    c  cold start (both: watch the time to the first fix)
--   z      new center for DRIFT      Space  stop and go on RAW
--   Del    reset everything          Enter  write a log row
--
-- The firmware switches on only what the US allows without a license: GPS,
-- Galileo and WAAS. GLONASS, BeiDou and QZSS stay off (ADR 0039).
--
-- Log rows (Enter, the first fix after a start, and every 60 s) go to
-- log_b<boot>.csv in the app's data folder, which file sync uploads. They
-- have no position in them unless LOG POS is on. No setting is saved but ORBIT
-- DATA, which the firmware keeps.

local C = {
  white = screen.WHITE, black = screen.BLACK, navy = screen.NAVY,
  yellow = screen.rgb(255, 255, 0), red = screen.rgb(255, 64, 64), orange = screen.rgb(255, 165, 0),
  grey = screen.rgb(128, 128, 128), lgrey = screen.rgb(170, 170, 170), green = screen.rgb(64, 224, 96),
  darkred = screen.rgb(72, 16, 16), dim = screen.rgb(73, 73, 85), cyan = screen.rgb(0, 255, 255),
}

local RATES = { 1, 2, 5, 10 }
local MOTIONS = { "portable", "still", "walking", "car", "boat", "air <1g", "air <2g", "air <4g" }
local FIX_MODES = { "2D only", "3D only", "2D or 3D" }
local LOG_EVERY_MS = 60000
local PTS = 120          -- DRIFT points kept
local RAW_ROWS = 11
-- The settings this app sends. The rest are the receiver's own, read from it.
local D = { gps = true, galileo = true, waas = false, rate = 1, motion = 0, gsv = 1, gst = 1, vtg = 0, gll = 0, zda = 0 }

local page = "set"
local PAGES = { set = "fix", fix = "sky", sky = "drift", drift = "raw", raw = "help", help = "set" }
local TITLES = { set = "SET", fix = "FIX", sky = "SKY", drift = "DRIFT", raw = "RAW" }
local cursor = 1
local msg, msgColor, msgUntil = "", C.white, 0
local on, why = false, ""
local s = {}              -- the settings, as gps.settings() has them
local logPos, mph, beeps = false, false, true
local st, fix, sats = {}, nil, {}
local nSeen, nUsed, meanCn0 = 0, 0, nil
local info = {}
local orb = nil           -- gps.assist(): the orbit data option, nil before firmware 0.23
local raw, rawAt, paused = {}, 0, false
local logName = "log_b" .. tostring(sys.boot or 0) .. ".csv"
local rows, logAt, readAt, drawAt, changedAt, firstSeen = 0, 0, 0, 0, 0, nil

-- DRIFT: positions as decimeters from the first one after a change
local px, py, pn, pAt = {}, {}, 0, 0
local lat0, lon0, lonScale = nil, nil, 1
local drift = nil         -- { cx, cy, r50, r95, max } in meters, over the points kept
local seenFix = nil       -- the last fix counted
-- No fix now, only a position the receiver carries on from an earlier one.
local old = false
local realAt = nil        -- when the last real fix came

-- sound and messages --------------------------------------------------------------

local function beep(freq, ms) if beeps then sound.tone(freq, ms or 30) end end
local function buzz() beep(160, 120) end
local function toggled(v) beep(v and 900 or 600, 60) end

local function say(text, color)
  msg, msgColor, msgUntil = text, color or C.white, sys.millis() + 4000
end

-- settings ------------------------------------------------------------------------

local function clearDrift() px, py, pn, pAt, lat0, drift = {}, {}, 0, 0, nil, nil end

local function settingChanged()
  changedAt = sys.millis()
  clearDrift()
end

local function push(name, value)
  local ok, err = gps.set(name, value)
  if not ok then
    say(name .. ": " .. tostring(err), C.red)
    buzz()
    return false
  end
  s = gps.settings() or s
  settingChanged()
  return true
end

local function toggle(name, on_, off)
  local v = s[name]
  if type(v) == "boolean" then v = not v else v = (v or 0) == 0 and (on_ or 1) or (off or 0) end
  if push(name, v) then toggled(v and v ~= 0) end
end

local function indexOf(list, v)
  for k, x in ipairs(list) do if x == v then return k end end
  return 1
end

local function changeRate(dir)
  local n = indexOf(RATES, s.rate) + dir
  if n < 1 or n > #RATES then buzz(); return end
  if push("rate", RATES[n]) then beep(400 + 300 * n) end
end

local function changeMotion(dir)
  if push("motion", ((s.motion or 0) + dir) % 8) then beep(600 + 100 * s.motion) end
end

-- One of the receiver's own settings: nil until it has said what it is.
local function changeOwn(name, dir, step, lo, hi)
  local v = s[name]
  if not v then say("the receiver hasn't said", C.orange); buzz(); return end
  local n = math.max(lo, math.min(hi, (v // step + dir) * step))
  if n == v then buzz(); return end
  if push(name, n) then beep(400 + 1000 * n // hi) end
end

local function others()
  local v = (s.vtg or 0) == 0 and 1 or 0
  if push("vtg", v) and push("gll", v) and push("zda", v) then toggled(v == 1) end
end

local function restart(kind)
  local ok, err = gps.restart(kind)
  if not ok then say(tostring(err), C.red); buzz(); return end
  fix, sats, nSeen, nUsed, meanCn0, firstSeen = nil, {}, 0, 0, nil, nil
  settingChanged()
  say(kind .. " start", C.orange)
  beep(500, 80)
end

local function start()
  local ok, err = gps.start()
  on, why = ok and true or false, tostring(err or "")
  s = gps.settings() or {}
  fix, sats, info, firstSeen = nil, {}, {}, nil
  nSeen, nUsed, meanCn0 = 0, 0, nil
  raw, rawAt, paused = {}, 0, false
  settingChanged()
end

local function resetAll()
  gps.stop() -- puts the receiver's own settings back
  logPos, mph = false, false
  start()
  if on then say("reset") end
  beep(500, 80)
end

-- log -----------------------------------------------------------------------------

local HEAD = "boot,uptime_ms,utc,why,since_s,gps,galileo,waas,rate_hz,motion,fix_mode,min_cn0,min_elev,min_sats,"
  .. "state,valid,held,quality,mode,dims,used,seen,cn0_mean,pdop,hdop,vdop,rms_m,err_lat_m,err_lon_m,err_alt_m,"
  .. "first_fix_ms,damaged,blocked,drift_n,drift_cep50_m,drift_r95_m,drift_max_m,lat_e7,lon_e7,alt_m,speed_mps,"
  .. "orbits_sent,orbits_taken\n"

-- True once the row is on the card.
local function writeRow(why_)
  logAt = sys.millis() + LOG_EVERY_MS
  if not storage.exists(logName) and not storage.write(logName, HEAD) then
    say("log: SD card error", C.red)
    return false
  end
  local function f(fmt, v) return v and string.format(fmt, v) or "" end
  local function b(v) return v and 1 or 0 end
  local x, d = fix or {}, drift or {}
  local fields = {
    sys.boot or 0, sys.millis(), sys.utc and sys.utc() or "", why_, (sys.millis() - changedAt) // 1000,
    b(s.gps), b(s.galileo), b(s.waas), s.rate or "", MOTIONS[(s.motion or 0) + 1], s.fix_mode or "", s.min_cn0 or "",
    s.min_elev or "", s.min_sats or "",
    st.state or "", b(x.valid), b(st.held), x.quality or "", x.mode or "", x.dims or "", nUsed, nSeen, f("%.1f", meanCn0),
    f("%.1f", x.pdop), f("%.1f", x.hdop), f("%.1f", x.vdop), f("%.1f", x.rms), f("%.1f", x.err_lat),
    f("%.1f", x.err_lon), f("%.1f", x.err_alt), st.first_fix_ms or "", st.damaged or "", st.blocked or "",
    pn, f("%.2f", d.r50), f("%.2f", d.r95), f("%.2f", d.max),
  }
  -- Where you are: only when asked for, because the log is synced.
  local where = logPos and x.valid
  fields[#fields + 1] = where and x.lat_e7 or ""
  fields[#fields + 1] = where and x.lon_e7 or ""
  fields[#fields + 1] = where and f("%.1f", x.alt) or ""
  fields[#fields + 1] = where and f("%.2f", x.speed) or ""
  fields[#fields + 1] = orb and orb.sent or 0
  fields[#fields + 1] = orb and orb.accepted or 0
  for k, v in ipairs(fields) do fields[k] = tostring(v) end
  if not storage.append(logName, table.concat(fields, ",") .. "\n") then
    say("log: SD card error", C.red)
    return false
  end
  rows = rows + 1
  return true
end

-- readings ------------------------------------------------------------------------

local M_PER_E7 = 0.0111319 -- meters in 1e-7 degrees of latitude

local function addPoint(f)
  if not lat0 then
    lat0, lon0 = f.lat_e7, f.lon_e7
    lonScale = math.cos(math.rad(f.lat_e7 / 1e7))
  end
  -- Whole-number differences first: a float has not enough digits for the rest.
  local x, y = (f.lon_e7 - lon0) * M_PER_E7 * lonScale * 10, (f.lat_e7 - lat0) * M_PER_E7 * 10
  if math.abs(x) > 1e6 or math.abs(y) > 1e6 then clearDrift(); return end -- 100 km: not drift
  pAt = pAt % PTS + 1
  px[pAt], py[pAt] = math.floor(x + 0.5), math.floor(y + 0.5)
  pn = math.min(PTS, pn + 1)
end

-- How far the points lie from their middle: half of them, 95% of them, all.
local function driftStats()
  if pn < 5 then drift = nil; return end
  local cx, cy = 0, 0
  for k = 1, pn do cx, cy = cx + px[k], cy + py[k] end
  cx, cy = cx / pn, cy / pn
  local r = {}
  for k = 1, pn do r[k] = math.sqrt((px[k] - cx) ^ 2 + (py[k] - cy) ^ 2) end
  table.sort(r)
  drift = { cx = cx / 10, cy = cy / 10, r50 = r[(pn + 1) // 2] / 10, r95 = r[math.ceil(pn * 0.95)] / 10, max = r[pn] / 10 }
end

local statsAt, heavyAt = 0, 0

local function read(now)
  st = gps.status()
  fix = gps.fix()
  if fix and fix.seq ~= seenFix then
    seenFix = fix.seq
    old = fix.valid and (fix.mode == "E" or fix.quality == 6)
    if fix.valid and not old then
      realAt = now
      addPoint(fix)
    end
  elseif not fix then
    old = false
  end
  local first = st.first_fix_ms and not firstSeen
  if now < heavyAt and not first then return end
  heavyAt = now + 500
  s = gps.settings() or s
  info = gps.info() or info
  orb = gps.assist and gps.assist()
  sats = gps.sats()
  nSeen, nUsed, meanCn0 = 0, 0, nil
  local sum = 0
  for _, v in ipairs(sats) do
    if v.cn0 > 0 then nSeen = nSeen + 1 end
    if v.used then nUsed, sum = nUsed + 1, sum + v.cn0 end
  end
  if nUsed > 0 then meanCn0 = sum / nUsed end
  driftStats()
  if first then
    firstSeen = st.first_fix_ms
    say(string.format("first fix after %.1f s", firstSeen / 1000), C.green)
    beep(1200, 60)
    writeRow("first_fix")
  end
end

local function takeLines()
  for _ = 1, 20 do
    local t, kind = gps.line()
    if not t then return end
    if page == "raw" and not paused then
      rawAt = rawAt % RAW_ROWS + 1
      raw[rawAt] = { t, kind }
    end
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

local function fixWord()
  if st.state ~= "running" then return st.state or "off", C.orange end
  if st.held then return "HELD BACK", C.red end
  if old then return "OLD POSITION", C.orange end
  if fix and fix.valid then
    return (fix.dims == 3 and "3D" or "2D") .. (fix.mode == "D" and " corrected" or " fix"), C.green
  end
  return "no fix yet", C.orange
end

local function header(now)
  screen.rect(0, 0, 240, 10, C.navy, true)
  local x = text(2, 1, "GPS", C.white)
  text(x + 6, 1, TITLES[page], C.yellow)
  local right, color = msg, msgColor
  if now >= msgUntil then
    right, color = fixWord()
    right = string.format("%s %d/%d", right, nUsed, nSeen)
  end
  right = right:sub(1, 39)
  x = 240 - 2 - 6 * #right
  screen.rect(x - 4, 0, 244 - x, 10, C.navy, true) -- a long message goes over the title
  text(x, 1, right, color)
end

local FOOT = {
  set = { { "\24\25", "pick" }, { "\27\26", "set" }, { "ENT", "log" }, { "TAB", "page" } },
  drift = { { "z", "center" }, { "ENT", "log" }, { "TAB", "page" } },
  raw = { { "SPC", "pause" }, { "o", "more" }, { "TAB", "page" } },
  other = { { "h", "hot" }, { "c", "cold" }, { "ENT", "log" }, { "TAB", "page" } },
}

local function footer()
  screen.rect(0, 125, 240, 10, C.darkred, true)
  local x = tag(2, 127, "DEL", C.red)
  x = text(x + 3, 127, "reset", C.white)
  for _, kv in ipairs(FOOT[page] or FOOT.other) do
    x = tag(x + 4, 127, kv[1], C.yellow)
    x = text(x + 3, 127, kv[2], C.white)
  end
end

local function onOff(v) return v and v ~= 0 and "on" or "off" end

-- The rows of the SET page: { keys, label, value, changed, note }.
-- What the orbit data does now, in 15 characters.
local function orbitNote()
  if not orb then return "needs fw 0.23" end
  if not orb.on then return "over Wi-Fi" end
  if orb.sent > 0 then return orb.sent .. " sent, " .. orb.accepted .. " ok" end
  if orb.why ~= "" then return orb.why:sub(1, 15) end
  if orb.satellites == 0 then return "from next start" end
  return orb.satellites .. " sat " .. (orb.age_min or 0) .. " min"
end

local function rowsNow()
  local function own(v, fmt) return v and string.format(fmt, v) or "?" end
  return {
    { "g", "GPS", onOff(s.gps), s.gps ~= D.gps, "US satellites" },
    { "e", "GALILEO", onOff(s.galileo), s.galileo ~= D.galileo, "EU satellites" },
    { "w", "WAAS", onOff(s.waas), s.waas ~= D.waas, "US corrections" },
    { "1/q", "RATE", (s.rate or 0) .. " Hz", s.rate ~= D.rate, "fixes a second" },
    { "m", "MOTION", MOTIONS[(s.motion or 0) + 1], s.motion ~= D.motion, "what to expect" },
    { "3/d", "FIX", s.fix_mode and FIX_MODES[s.fix_mode] or "?", false, "receiver's own" },
    { "4/r", "MIN SIG", own(s.min_cn0, "%d dBHz"), false, "weakest used" },
    { "5/t", "MIN ELEV", own(s.min_elev, "%d deg"), false, "lowest used" },
    { "6/y", "MIN SATS", own(s.min_sats, "%d"), false, "for a fix" },
    { "v", "SAT LIST", s.gsv == 1 and "each fix" or s.gsv == 0 and "off" or "every " .. tostring(s.gsv), s.gsv ~= D.gsv, "for SKY" },
    { "n", "ERRORS", onOff(s.gst), s.gst ~= D.gst, "accuracy guess" },
    { "o", "MORE RAW", onOff(s.vtg), s.vtg ~= D.vtg, "VTG GLL ZDA" },
    { "h", "HOT START", "go", false, "keeps orbits" },
    { "c", "COLD START", "go", false, "forgets the sky" },
    { "a", "ORBIT DATA", onOff(orb and orb.on), orb and orb.on, orbitNote() },
    { "p", "LOG POS", onOff(logPos), logPos, logPos and "GETS SYNCED" or "position in log" },
    { "u", "SPEED", mph and "mph" or "km/h", mph, nil },
    { "k", "SOUND", onOff(beeps), not beeps, "key beeps" },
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
    text(92, y, r[3], r[4] and C.orange or C.white)
    if r[5] then text(146, y, r[5], r[5] == "GETS SYNCED" and C.red or (sel and C.lgrey or C.grey)) end
  end
  local h = 100 * VISIBLE // #list
  screen.rect(238, 11 + (100 - h) * (first - 1) // math.max(1, #list - VISIBLE), 2, h, C.grey, true)
  screen.rect(0, 111, 240, 1, C.dim, true)
  local x = pair(2, 114, "SIGNAL", meanCn0 and string.format("%.0fdBHz", meanCn0) or "-", C.cyan)
  x = pair(x, 114, "HDOP", fix and fix.hdop and string.format("%.1f", fix.hdop) or "-")
  pair(x, 114, "DRIFT", drift and string.format("%.1fm", drift.r50) or "-")
end

-- 1e-7 degrees as text, digit by digit: a float would lose the last ones.
local function degrees(v, pos, neg)
  local a = math.abs(v)
  return string.format("%d.%06d\248 %s", a // 10000000, a % 10000000 // 10, v < 0 and neg or pos)
end

local function speedText(mps)
  if mph then return string.format("%.1f mph", mps * 2.23694) end
  return string.format("%.1f km/h", mps * 3.6)
end

local DIRS = { "N", "NE", "E", "SE", "S", "SW", "W", "NW" }

-- How long ago the last real fix was, if this app saw it.
local function oldAge()
  if not realAt then return "age unknown" end
  local sec = (sys.millis() - realAt) // 1000
  if sec < 100 then return sec .. " s old" end
  return sec < 6000 and sec // 60 .. " min old" or sec // 3600 .. " h old"
end

local function drawFix()
  local f = fix or {}
  if f.valid then
    local color = old and C.orange or C.cyan
    screen.text(2, 14, degrees(f.lat_e7, "N", "S"), color, 2)
    screen.text(2, 32, degrees(f.lon_e7, "E", "W"), color, 2)
    if old then
      tag(166, 16, "OLD", C.orange)
      text(166, 26, oldAge(), C.white)
      text(166, 36, "no fix now", C.lgrey)
    end
  else
    screen.text(2, 14, st.held and "held back" or "no position", C.orange, 2)
    if st.held then
      text(2, 34, "made with satellites the US doesn't", C.white)
      text(2, 44, "allow: telling the receiver again", C.white)
    else
      text(2, 34, "Needs open sky. A cold start takes 23 s", C.lgrey)
      text(2, 44, "at best, minutes near a window.", C.lgrey)
    end
  end
  local x = pair(2, 54, "ALT", f.alt and string.format("%.1f m", f.alt) or "-")
  pair(math.max(x, 92), 54, "GEOID", f.geoid and string.format("%+.1f m", f.geoid) or "-")
  x = pair(2, 64, "SPEED", f.speed and speedText(f.speed) or "-")
  local dir = f.course and f.speed and f.speed > 0.5
  pair(math.max(x, 92), 64, "COURSE", dir and string.format("%.0f\248 %s", f.course, DIRS[math.floor(f.course / 45 + 0.5) % 8 + 1]) or "-")
  x = pair(2, 74, "UTC", (f.date or "----------") .. " " .. (f.time or "--:--:--"))
  screen.rect(0, 85, 240, 1, C.dim, true)
  x = pair(2, 89, "DOP", string.format("P%s H%s V%s", f.pdop or "-", f.hdop or "-", f.vdop or "-"))
  local word = f.hdop and (f.hdop < 1 and "ideal" or f.hdop < 2 and "good" or f.hdop < 5 and "fair" or "poor") or ""
  text(x, 89, word, C.lgrey)
  -- 999 m is what the receiver says when it doesn't know.
  local lat, lon, up = f.err_lat, f.err_lon, f.err_alt
  local across = lat and lon and (math.max(lat, lon) < 999 and string.format("%.1f m across", math.sqrt(lat ^ 2 + lon ^ 2)) or "unknown")
  x = pair(2, 99, "ERROR", across or "-")
  if up and up < 999 then text(x, 99, string.format("%.1f m up", up), C.white) end
  x = pair(2, 109, "FIRST FIX", firstSeen and string.format("%.1f s", firstSeen / 1000)
    or string.format("%d s..", (st.since_ms or 0) // 1000), firstSeen and C.white or C.orange)
  pair(x, 109, "ANTENNA", info.antenna ~= "" and info.antenna or "?")
end

local SYS_COLOR = { GPS = C.green, Galileo = C.cyan, WAAS = C.yellow }
local SYS_LETTER = { GPS = "G", Galileo = "E", WAAS = "S" }

local function drawSky()
  local cx, cy, R = 54, 68, 50
  screen.circle(cx, cy, R, C.dim)
  screen.circle(cx, cy, R * 2 // 3, C.dim)
  screen.circle(cx, cy, R // 3, C.dim)
  text(cx - 2, cy - R - 3, "N", C.grey)
  text(cx + R - 4, cy - 3, "E", C.grey)
  if s.min_elev and s.min_elev > 0 then screen.circle(cx, cy, R * (90 - s.min_elev) // 90, C.darkred) end
  table.sort(sats, function(a, b) return a.cn0 > b.cn0 end)
  for _, v in ipairs(sats) do
    if v.elev and v.az then
      local r, a = R * (90 - v.elev) / 90, math.rad(v.az)
      local x, y = math.floor(cx + r * math.sin(a) + 0.5), math.floor(cy - r * math.cos(a) + 0.5)
      screen.circle(x, y, 3, v.cn0 > 0 and SYS_COLOR[v.sys] or C.grey, v.used)
    end
  end
  -- The strongest signals: a bar each, filled when the fix uses it.
  text(112, 12, "dB-Hz  \219 used", C.grey)
  if #sats == 0 then
    text(112, 40, s.gsv == 0 and "satellite list off" or "nothing heard yet", C.orange)
    text(112, 50, s.gsv == 0 and "(v turns it on)" or "", C.grey)
  end
  for k = 1, math.min(10, #sats) do
    local v = sats[k]
    local y = 13 + k * 9
    local color = SYS_COLOR[v.sys]
    text(112, y, string.format("%s%02d", SYS_LETTER[v.sys], v.id % 1000), color)
    local w = math.min(80, v.cn0 * 80 // 55)
    if w > 0 then screen.rect(138, y, w, 7, color, v.used) end
    text(222, y, v.cn0 > 0 and tostring(v.cn0) or "-", C.white)
  end
  local n = { GPS = 0, Galileo = 0, WAAS = 0 }
  for _, v in ipairs(sats) do n[v.sys] = n[v.sys] + (v.cn0 > 0 and 1 or 0) end
  if (st.blocked or 0) > 0 then
    text(112, 116, "OTHERS SEEN: " .. st.blocked, C.red)
  else
    local x = text(112, 116, "G" .. n.GPS, C.green)
    x = text(x + 6, 116, "E" .. n.Galileo, C.cyan)
    text(x + 6, 116, "S" .. n.WAAS, C.yellow)
  end
end

local SCALES = { 1, 2, 5, 10, 25, 50, 100, 500, 2500, 10000 } -- meters from the middle to the edge

local function drawDrift()
  local cx, cy, R = 54, 68, 50
  screen.rect(cx - R, cy - R, 2 * R + 1, 2 * R + 1, C.dim, false)
  screen.line(cx - R, cy, cx + R, cy, C.navy)
  screen.line(cx, cy - R, cx, cy + R, C.navy)
  if not drift then
    text(116, 20, "Lay it still.", C.white)
    text(116, 34, pn > 0 and pn .. " of 5 points" or "Waiting for a", C.lgrey)
    text(116, 44, pn > 0 and "" or "new fix.", C.lgrey)
    return
  end
  local scale = SCALES[#SCALES]
  for _, m in ipairs(SCALES) do if m >= drift.max then scale = m; break end end
  local k10 = R / (scale * 10)
  for k = 1, pn do
    local x, y = (px[k] - drift.cx * 10) * k10, (py[k] - drift.cy * 10) * k10
    x, y = math.max(-R, math.min(R, x)), math.max(-R, math.min(R, y))
    screen.pixel(math.floor(cx + x + 0.5), math.floor(cy - y + 0.5), k == pAt and C.white or C.green)
  end
  local x, y = (px[pAt] - drift.cx * 10) * k10, (py[pAt] - drift.cy * 10) * k10
  x, y = math.max(-R, math.min(R, x)), math.max(-R, math.min(R, y))
  screen.circle(math.floor(cx + x + 0.5), math.floor(cy - y + 0.5), 2, C.white)
  screen.circle(cx, cy, math.floor(drift.r50 / scale * R + 0.5), C.yellow)
  text(116, 14, "to the edge " .. scale .. " m", C.grey)
  pair(116, 28, "HALF IN", string.format("%.1f m", drift.r50), C.yellow)
  pair(116, 38, "95% IN ", string.format("%.1f m", drift.r95))
  pair(116, 48, "ALL IN ", string.format("%.1f m", drift.max))
  pair(116, 62, "POINTS", pn .. "/" .. PTS)
  pair(116, 72, "HDOP", fix and fix.hdop and string.format("%.1f", fix.hdop) or "-")
  pair(116, 82, "SIGNAL", meanCn0 and string.format("%.0f dBHz", meanCn0) or "-")
  text(116, 98, "from their middle;", C.grey)
  text(116, 107, "a change starts over", C.grey)
end

local function drawRaw()
  local y = 12
  for k = 1, RAW_ROWS do
    local r = raw[(rawAt + k - 1) % RAW_ROWS + 1]
    if r then
      text(0, y, r[1]:sub(1, 40), r[2] == "sent" and C.yellow or r[2] == "damaged" and C.red or C.white)
      y = y + 8
    end
  end
  if #raw == 0 then text(2, 20, "waiting for the receiver...", C.lgrey) end
  screen.rect(0, 101, 240, 1, C.dim, true)
  local x = pair(2, 104, "LINES", tostring(st.lines or 0))
  x = pair(x, 104, "BAD", tostring(st.damaged or 0), (st.damaged or 0) > 0 and C.orange or C.white)
  x = pair(x, 104, "BLOCKED", tostring(st.blocked or 0), (st.blocked or 0) > 0 and C.red or C.white)
  if paused then tag(203, 104, "PAUSE", C.orange) end
  local soft = info.software ~= "" and info.software or "?"
  x = pair(2, 114, "FW", (soft or "?"):sub(1, 18))
  pair(x, 114, "HAS", info.signals and info.signals ~= "" and info.signals:gsub("^%x+,", ""):sub(1, 14) or "?")
end

local HELP = {
  "Tab: SET FIX SKY DRIFT RAW HELP",
  "Letters work on every page.",
  "g GPS  e Galileo  w WAAS  1q rate",
  "m motion  3d 2D/3D  v sat list  n errors",
  "4r signal, 5t elevation, 6y satellites:",
  "   what a satellite needs to be used",
  "h hot start  c cold start  o more raw",
  "DRIFT: lay it still; z starts over",
  "US rules: no GLONASS, BeiDou or QZSS",
  "p log positions: they get SYNCED",
  "u mph  k beeps  Enter log  Del reset",
  "Fn+Esc leaves; the settings go back.",
  "a GPS orbits from NOAA over Wi-Fi",
}

local function drawHelp()
  for k, line in ipairs(HELP) do
    text(0, 6 + (k - 1) * 10, line, k == 1 and C.yellow or ((k == 9 or k == 10) and C.orange or C.white))
  end
end

local function drawNone()
  screen.text(18, 14, "No GPS receiver", C.red, 2)
  text(12, 40, on and "Nothing answers at any speed." or why, C.orange)
  text(12, 56, "Switch the Cardputer off, plug in the", C.white)
  text(12, 66, "Cap LoRa-1262, its LoRa antenna on,", C.white)
  text(12, 76, "and switch it on again.", C.white)
  if on then text(12, 90, string.format("Still trying: %d baud", st.baud or 0), C.lgrey) end
  local x = tag(12, 108, "DEL", C.red)
  text(x + 4, 108, "try again", C.white)
end

local function drawScreen(now)
  screen.clear(C.black)
  if page == "help" then drawHelp(); return end
  if not on or st.state == "silent" then drawNone(); return end
  header(now)
  if page == "set" then drawSet()
  elseif page == "fix" then drawFix()
  elseif page == "sky" then drawSky()
  elseif page == "drift" then drawDrift()
  else drawRaw() end
  footer()
end

-- keys ----------------------------------------------------------------------------

-- The rows of the SET page, in order: what left (-1) and right (+1) do.
local ITEMS = {
  function() toggle("gps") end,
  function() toggle("galileo") end,
  function() toggle("waas") end,
  changeRate,
  changeMotion,
  function(d) changeOwn("fix_mode", d, 1, 1, 3) end,
  function(d) changeOwn("min_cn0", d, 1, 0, 50) end,
  function(d) changeOwn("min_elev", d, 5, 0, 60) end,
  function(d) changeOwn("min_sats", d, 1, 3, 12) end,
  function(d)
    local n = (s.gsv or 0) + d
    if n < 0 or n > 9 then buzz() elseif push("gsv", n) then beep(500 + 80 * n) end
  end,
  function() toggle("gst") end,
  others,
  function() restart("hot") end,
  function() restart("cold") end,
  function()
    if not orb then buzz(); return end
    local want = not orb.on
    local ok, err = gps.assist(want)
    if not ok then say(tostring(err), C.red); buzz(); return end
    orb = gps.assist()
    say(want and "orbits come when you next open this app" or "off: orbits and rough place erased")
    toggled(want)
  end,
  function()
    logPos = not logPos
    if logPos then say("positions will be synced", C.red) else say("no positions in the log") end
    toggled(logPos)
  end,
  function() mph = not mph; toggled(mph) end,
  function() beeps = not beeps; sound.tone(beeps and 900 or 600, 60) end,
}

-- shortcut -> its row, negative for down
local SHORTCUTS = {
  g = 1, e = 2, w = 3, ["1"] = 4, q = -4, m = 5, ["3"] = 6, d = -6, ["4"] = 7, r = -7, ["5"] = 8, t = -8,
  ["6"] = 9, y = -9, v = 10, n = 11, o = 12, h = 13, c = 14, a = 15, p = 16, u = 17, k = 18,
}

-- Arrow keys arrive as k.up.. with Fn, or as the plain ; . , / characters.
local ARROWS = { [";"] = "up", ["."] = "down", [","] = "left", ["/"] = "right" }

-- lifecycle -----------------------------------------------------------------------

function on_start()
  screen.buffered(true)
  if not gps then
    screen.clear(C.black)
    text(4, 60, "GPS Lab needs firmware 0.22 or newer", C.white)
    screen.show()
    return
  end
  start()
  logAt = sys.millis() + LOG_EVERY_MS
end

function on_key(k)
  if not gps then return end
  drawAt = 0 -- show the change at once
  local c = k.char and k.char:lower()
  if k.backspace or k.delete then resetAll(); return end
  if k.tab then
    page = PAGES[page]
    raw, rawAt, paused = {}, 0, false
    beep(700, 15)
    return
  end
  if not on or st.state ~= "running" then return end
  if k.enter then
    if writeRow("mark") then
      say("log row " .. rows .. " written")
      beep(880, 200)
    else
      buzz()
    end
    return
  end
  local arrow = k.up and "up" or k.down and "down" or k.left and "left" or k.right and "right" or (c and ARROWS[c])
  if arrow == "up" or arrow == "down" then
    if page == "help" then page = "set" end
    cursor = (cursor - 1 + (arrow == "up" and -1 or 1)) % #ITEMS + 1
    beep(700 + 30 * cursor, 15)
  elseif arrow then
    ITEMS[cursor](arrow == "right" and 1 or -1)
  elseif c == " " then
    if page == "raw" then paused = not paused; toggled(not paused) end
  elseif c == "z" then
    clearDrift()
    say("drift starts over")
    beep(1000, 60)
  elseif c == "v" then
    cursor = 10
    toggle("gsv")
  elseif c and SHORTCUTS[c] then
    cursor = math.abs(SHORTCUTS[c])
    ITEMS[cursor](SHORTCUTS[c] > 0 and 1 or -1)
  end
end

function on_frame()
  if not gps then return end
  local now = sys.millis()
  if on then
    takeLines()
    if now >= readAt then
      readAt = now + 90 -- a fix every 100 ms at most
      read(now)
    end
    if st.state == "running" and now >= logAt then writeRow("auto") end
  end
  if now >= drawAt then
    drawScreen(now)
    screen.show()
    drawAt = now + 250
  end
end
