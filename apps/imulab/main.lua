-- IMU Lab
-- version: 0.1
-- category: hardware
-- Change the motion sensor's settings by hand (BMI270 accelerometer and
-- gyroscope) and see its live readings, noise, tilt and battery drain
-- (issue #54, ADR 0035).
--
-- Tab switches pages: SET (the settings), LIVE (numbers, graph, bubble
-- level), HELP. On SET, up/down pick a row and left/right change it (Fn or
-- the plain ; . , / keys). The letter keys are shortcuts that work on every
-- page and move the cursor to their row:
--   a      accelerometer on/off      g      gyroscope on/off
--   1 / q  accel rate up/down        4 / t  gyro rate up/down
--   2 / w  accel range               5 / y  gyro range
--   3 / e  accel filter              6 / u  gyro filter
--   r      accel performance mode    h      gyro mode: low power, normal, perf
--   p      advanced power save (the low-power modes need it)
--   s      step counter              m      any-motion / no-motion
--   7 / i  I2C reads per frame (1 .. 32), to load the bus the keyboard shares
--   v      graph: accel or gyro      l      limit break (settings outside
--   k      key beeps                        the datasheet's table)
--   Del    reset everything     Enter  write a log row
-- Noise is the standard deviation of the last 64 readings (about 2 s): keep
-- the device still. Noise and drain restart at each change. Log rows (Enter,
-- and every 60 s) go to log_b<boot>.csv in the app's data folder. Nothing is
-- saved: leaving the app (Fn+Esc) puts the sensor back as it was at boot.

local C = {
  white = screen.WHITE, black = screen.BLACK, navy = screen.NAVY,
  yellow = screen.rgb(255, 255, 0), red = screen.rgb(255, 64, 64), orange = screen.rgb(255, 165, 0),
  grey = screen.rgb(128, 128, 128), lgrey = screen.rgb(170, 170, 170), green = screen.rgb(64, 224, 96),
  darkred = screen.rgb(72, 16, 16), dim = screen.rgb(73, 73, 85), cyan = screen.rgb(0, 255, 255),
}

local AODR = { 0.78, 1.56, 3.12, 6.25, 12.5, 25, 50, 100, 200, 400, 800, 1600 } -- index = register code
local GODR = { 25, 50, 100, 200, 400, 800, 1600, 3200 }                        -- codes 6..13
local ARANGE = { 2, 4, 8, 16 }
local GRANGE = { 125, 250, 500, 1000, 2000 }
local ABWP_PERF = { [0] = "osr4", "osr2", "normal", "cic", "res4", "res5", "res6", "res7" }
local GBWP = { [0] = "osr4", "osr2", "normal", "reserved" }
local GMODES = { "low power", "normal", "perf" } -- filter_perf / noise_perf off-off, on-off, on-on
local POLLS = { 1, 2, 4, 8, 16, 32 }
local N = 160              -- samples kept: the graph is 1 px per sample
local NOISE_N = 64         -- samples in the noise figure
local LOG_EVERY_MS = 60000

-- Defaults: what the firmware sets up at boot (M5Unified), read back in on_start.
local D = { acc = true, aodr = 8, arange = 3, abwp = 2, aperf = true,
  gyro = true, godr = 4, grange = 5, gbwp = 2, gmode = 2, ps = false,
  steps = false, motion = false, poll = 1, graph = "acc", limit = false, sound = true }
local s = {}
local page = "set"          -- set, live, help
local cursor = 1
local msg, msgColor, msgUntil = "", C.white, 0

-- readings
local ring = { {}, {}, {}, {}, {}, {} } -- ax ay az gx gy gz, N each
local ringAt, ringN = 0, 0
local last = { 0, 0, 0, 0, 0, 0 }
local noise = nil           -- { 6 standard deviations } once NOISE_N readings are in
local readUs = 0            -- one imu.read(), averaged
local readErrs = 0
local fresh, freshRate, freshAt = 0, 0, 0 -- new samples (values changed) per second
local imuTemp, chipTemp, info = nil, nil, nil
local steps, moves, stills, lastEvent = 0, 0, 0, "-"
local mvRing, mvAt = {}, 1
local mvHist, histAt = {}, 0
local changedAt = 0
local keyCount, lastKey = 0, "-"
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
local function toggled(on) beep(on and 900 or 600, 60) end

local function say(text, color)
  msg, msgColor, msgUntil = text, color or C.white, sys.millis() + 5000
end

-- settings ------------------------------------------------------------------------

local function settingChanged()
  changedAt = sys.millis()
  mvRing, mvAt = {}, 1
  mvHist, histAt = {}, changedAt + 5000
  ringAt, ringN, noise = 0, 0, nil
end

-- The datasheet's table (as imu_logic.h): what needs the limit break.
local function accInSpec(odr, bwp, perf)
  if perf then return odr >= 5 and bwp <= 3 end
  return odr <= 10
end
local function gyrInSpec(bwp) return bwp <= 2 end

local function accOk() return accInSpec(s.aodr, s.abwp, s.aperf) end
local function gyrOk() return gyrInSpec(s.gbwp) end

local readBack -- below
local unknown = false -- a write failed and the chip couldn't be read back either

-- After a failed write the chip may hold the old setting, the new one or half
-- of each: show what it really has, or say that it is unknown.
local function failed(what, err)
  buzz()
  if readBack() then
    say(what .. ": " .. tostring(err), C.red)
  else
    unknown = true
    say(what .. ": " .. tostring(err) .. ", state ?", C.red)
  end
  return false
end

local function written(ok, what, err)
  if not ok then return failed(what, err) end
  return true
end

local function applyAcc()
  local ok, err = imu.accel(AODR[s.aodr], ARANGE[s.arange], s.abwp, s.aperf)
  return written(ok, "accel", err)
end

local function applyGyro()
  local ok, err = imu.gyro(GODR[s.godr], GRANGE[s.grange], s.gbwp, s.gmode >= 2, s.gmode == 3)
  return written(ok, "gyro", err)
end

local function applyPower()
  local ok, err = imu.power(s.acc, s.gyro, true, s.ps)
  return written(ok, "power", err)
end

-- Changes one field of `s` by `dir` within 1..n (or lo..hi), checks the
-- datasheet, writes the sensor. `which` is "acc" or "gyro".
local function change(field, lo, hi, dir, which)
  local n = s[field] + dir
  if n < lo or n > hi then buzz(); return end
  local old = s[field]
  s[field] = n
  local inSpec = which == "acc" and accOk() or (which == "gyro" and gyrOk())
  if not inSpec and not s.limit then
    s[field] = old
    say("outside the datasheet: LIMIT", C.orange)
    buzz()
    return
  end
  local ok
  if which == "acc" then ok = applyAcc() else ok = applyGyro() end
  if ok then blip((n - lo) / math.max(1, hi - lo)) end
  settingChanged()
end

local function toggle(field, apply)
  s[field] = not s[field]
  if apply == "acc" and not accOk() and not s.limit then
    s[field] = not s[field]
    say("outside the datasheet: LIMIT", C.orange)
    buzz()
    return
  end
  local ok = true
  if apply == "acc" then ok = applyAcc() elseif apply == "power" then ok = applyPower() end
  if ok then toggled(s[field]) end
  settingChanged()
end

local function setFeature(field, name)
  local on = not s[field]
  local ok, err = imu.feature(name, on)
  if not ok then failed(name, err); settingChanged(); return end
  s[field] = on
  if on and not s.acc then say(name .. " needs the accel on", C.orange) end
  toggled(on)
  settingChanged()
end

local function toggleLimit()
  s.limit = not s.limit
  toggled(s.limit)
  if not s.limit and (not accOk() or not gyrOk()) then -- back inside the table
    local ok = true
    if not accOk() then s.aodr, s.abwp, s.aperf = D.aodr, D.abwp, D.aperf; ok = applyAcc() end
    if not gyrOk() then s.gbwp = D.gbwp; ok = applyGyro() and ok end
    if ok then say("back inside the datasheet") end -- else failed() said why
    settingChanged()
  end
end

-- What the sensor says now, into `s` (at the start: the firmware's defaults).
readBack = function()
  local i = imu.info()
  if not i then return nil end
  unknown = false
  s.acc, s.gyro, s.ps = i.acc, i.gyro, i.power_save
  for k, v in ipairs(AODR) do if math.abs(v - i.acc_odr) < 0.05 then s.aodr = k end end
  for k, v in ipairs(GODR) do if v == math.floor(i.gyro_odr + 0.5) then s.godr = k end end
  for k, v in ipairs(ARANGE) do if v == i.acc_range then s.arange = k end end
  for k, v in ipairs(GRANGE) do if v == i.gyro_range then s.grange = k end end
  s.abwp, s.aperf, s.gbwp = i.acc_bwp, i.acc_perf, i.gyro_bwp
  s.gmode = (not i.gyro_perf) and 1 or (i.gyro_noise and 3 or 2)
  s.steps, s.motion = i.steps, i.motion
  return i
end

local function resetAll()
  local ok, err = imu.reset()
  local keep = { graph = s.graph, sound = s.sound }
  s = copy(D)
  s.graph, s.sound = keep.graph, keep.sound
  info = readBack() or info
  steps, moves, stills, lastEvent = 0, 0, 0, "-"
  if ok and not unknown then say("reset: as at boot") else say("reset: " .. tostring(err or "state ?"), C.red) end
  settingChanged()
  beep(500, 80)
end

-- readings ------------------------------------------------------------------------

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

local function computeNoise()
  if ringN < NOISE_N then noise = nil; return end
  local sd = {}
  for a = 1, 6 do
    local r, sum, sq = ring[a], 0, 0
    for k = 0, NOISE_N - 1 do
      local v = r[(ringAt - k - 1) % N + 1]
      sum = sum + v
      sq = sq + v * v
    end
    local mean = sum / NOISE_N
    sd[a] = math.sqrt(math.max(0, sq / NOISE_N - mean * mean))
  end
  noise = sd
end

local function poll()
  local n = POLLS[s.poll]
  local got = false
  local t0 = sys.micros()
  for _ = 1, n do
    local a1, a2, a3, g1, g2, g3 = imu.read()
    if a1 then
      -- A new sample from either sensor, in any axis, counts: every read, so
      -- NEW shows the real rate up to POLL reads a frame.
      if a1 ~= last[1] or a2 ~= last[2] or a3 ~= last[3] or g1 ~= last[4] or g2 ~= last[5]
        or g3 ~= last[6] then
        fresh = fresh + 1
      end
      last[1], last[2], last[3], last[4], last[5], last[6] = a1, a2, a3, g1, g2, g3
      got = true
    else
      readErrs = readErrs + 1
    end
  end
  readUs = readUs + ((sys.micros() - t0) / n - readUs) / 8
  if not got then return end
  ringAt = ringAt % N + 1
  for a = 1, 6 do ring[a][ringAt] = last[a] end
  ringN = math.min(N, ringN + 1)
end

local function pollEvents()
  if not (s.steps or s.motion) then return end
  local n, moved, still = imu.events()
  if not n then return end
  if n ~= steps then steps = n; lastEvent = "step" end
  if moved then moves = moves + 1; lastEvent = "move" end
  if still then stills = stills + 1; lastEvent = "still" end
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
    readAt = now + 1000
    imuTemp = imu.temp()
    chipTemp = sys.temp and sys.temp() or nil
    info = imu.info() or info
    computeNoise()
    freshRate, fresh = fresh * 1000 // math.max(1, now - freshAt), 0
    freshAt = now
  end
end

local function tiltDeg(ax, ay, az)
  local pitch = math.deg(math.atan(-ax, math.sqrt(ay * ay + az * az)))
  local roll = math.deg(math.atan(ay, az))
  return pitch, roll
end

local function busMs() return POLLS[s.poll] * readUs / 1000 end

local function writeRow(why)
  if not storage.exists(logName) then
    storage.write(logName, "boot,uptime_ms,utc,why,bat_mv,drain_mv_min,since_s,chip_temp_c,imu_temp_c,"
      .. "acc_on,acc_odr,acc_range,acc_bwp,acc_perf,gyro_on,gyro_odr,gyro_range,gyro_bwp,gyro_mode,"
      .. "power_save,steps_on,motion_on,poll,read_us,bus_ms,fresh_hz,ax,ay,az,gx,gy,gz,"
      .. "sd_ax_mg,sd_ay_mg,sd_az_mg,sd_gx_dps,sd_gy_dps,sd_gz_dps,pitch,roll,steps,moves,stills,"
      .. "read_errs,keys,err_reg,limit,state_unknown\n")
  end
  local mv, dr = batteryAvg(), drain()
  local p, r = tiltDeg(last[1], last[2], last[3])
  local function f(fmt, v) return v and string.format(fmt, v) or "" end
  local function b(v) return v and 1 or 0 end
  local nz = noise or {}
  local fields = {
    sys.boot or 0, sys.millis(), sys.utc and sys.utc() or "", why,
    mv and math.floor(mv + 0.5) or "", f("%.2f", dr), sinceS(), f("%.1f", chipTemp), f("%.2f", imuTemp),
    b(s.acc), AODR[s.aodr], ARANGE[s.arange], s.abwp, b(s.aperf),
    b(s.gyro), GODR[s.godr], GRANGE[s.grange], s.gbwp, (GMODES[s.gmode]:gsub(" ", "_")),
    b(s.ps), b(s.steps), b(s.motion), POLLS[s.poll], f("%.0f", readUs), f("%.2f", busMs()), freshRate,
    f("%.4f", last[1]), f("%.4f", last[2]), f("%.4f", last[3]),
    f("%.3f", last[4]), f("%.3f", last[5]), f("%.3f", last[6]),
    f("%.2f", nz[1] and nz[1] * 1000), f("%.2f", nz[2] and nz[2] * 1000), f("%.2f", nz[3] and nz[3] * 1000),
    f("%.3f", nz[4]), f("%.3f", nz[5]), f("%.3f", nz[6]),
    f("%.1f", p), f("%.1f", r), steps, moves, stills,
    readErrs, keyCount, info and info.err or "", b(s.limit), b(unknown),
  }
  for k, v in ipairs(fields) do fields[k] = tostring(v) end
  storage.append(logName, table.concat(fields, ",") .. "\n")
  rows = rows + 1
  logAt = sys.millis() + LOG_EVERY_MS
end

-- drawing (Font0 is 6 x 8; 40 characters a line; "\241" is +-, "\248" degrees) --

local function text(x, y, str, color)
  screen.text(x, y, str, color, 1)
  return x + #str * 6
end

local function tag(x, y, str, bg)
  screen.rect(x, y - 1, #str * 6 + 1, 8, bg, true)
  text(x + 1, y, str, C.black)
  return x + #str * 6 + 1
end

local function header(now)
  screen.rect(0, 0, 240, 10, C.navy, true)
  local x = text(2, 1, "IMU Lab", C.white)
  text(x + 6, 1, page == "set" and "SET" or "LIVE", C.yellow)
  local right, color = msg, msgColor
  if now >= msgUntil and unknown then
    right, color = "settings ? (Del)", C.red -- a write failed and couldn't be read back
  elseif now >= msgUntil then
    local mv = batteryAvg()
    right, color = mv and string.format("%dmV", math.floor(mv + 0.5)) or "--mV", C.white
  end
  text(240 - 2 - 6 * #right, 1, right, color)
end

local function footer()
  screen.rect(0, 125, 240, 10, C.darkred, true)
  local x = tag(2, 127, "DEL", C.red)
  x = text(x + 3, 127, "reset", C.white)
  local keys = page == "set" and { { "\24\25", "pick" }, { "\27\26", "set" }, { "ENT", "log" }, { "TAB", "page" } }
    or { { "ENT", "log" }, { "TAB", "page" }, { "v", "graph" } }
  for _, kv in ipairs(keys) do
    x = tag(x + 5, 127, kv[1], C.yellow)
    x = text(x + 3, 127, kv[2], C.white)
  end
end

local function abwpName()
  if s.aperf then return ABWP_PERF[s.abwp] end
  return "avg " .. (1 << s.abwp)
end

local function onOff(v) return v and "on" or "off" end

-- The rows of the SET page: { keys, label, value, changed, note }.
local function rowsNow()
  local function spec(ok)
    if ok then return nil end
    return "OUT OF SPEC"
  end
  local aLsb = ARANGE[s.arange] / 32.768
  local gLsb = GRANGE[s.grange] / 32.768
  return {
    { "a", "ACCEL", onOff(s.acc), s.acc ~= D.acc, s.aperf and "performance" or "low power" },
    { "1/q", "A RATE", AODR[s.aodr] .. " Hz", s.aodr ~= D.aodr, spec(accOk()) },
    { "2/w", "A RANGE", "\241" .. ARANGE[s.arange] .. " g", s.arange ~= D.arange,
      string.format("%.3f mg/lsb", aLsb) },
    { "3/e", "A FILTER", abwpName(), s.abwp ~= D.abwp, spec(accOk()) or (s.aperf and "oversampling" or "averaging") },
    { "r", "A PERF", onOff(s.aperf), s.aperf ~= D.aperf, s.aperf and "" or "low power needs PS" },
    { "g", "GYRO", onOff(s.gyro), s.gyro ~= D.gyro, nil },
    { "4/t", "G RATE", GODR[s.godr] .. " Hz", s.godr ~= D.godr, nil },
    { "5/y", "G RANGE", "\241" .. GRANGE[s.grange] .. "\248/s", s.grange ~= D.grange,
      string.format("%.1f m\248/s/lsb", gLsb) },
    { "6/u", "G FILTER", GBWP[s.gbwp], s.gbwp ~= D.gbwp, spec(gyrOk()) },
    { "h", "G MODE", GMODES[s.gmode], s.gmode ~= D.gmode, s.gmode == 1 and "needs PS" or nil },
    { "p", "PWR SAVE", onOff(s.ps), s.ps ~= D.ps, "adv. power save" },
    { "s", "STEPS", onOff(s.steps), s.steps ~= D.steps, s.steps and (steps .. " steps") or "step counter" },
    { "m", "MOTION", onOff(s.motion), s.motion ~= D.motion,
      s.motion and (moves .. " moves " .. stills .. " still") or "any/no-motion" },
    { "7/i", "POLL", POLLS[s.poll] .. "/frame", s.poll ~= D.poll, string.format("bus %.1f ms", busMs()) },
    { "v", "GRAPH", s.graph == "acc" and "accel" or "gyro", false, "on LIVE" },
    { "l", "LIMIT", s.limit and "ON" or "off", s.limit, "off-datasheet" },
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
    local x = text(80, y, r[3], r[4] and C.orange or C.white)
    if r[5] and r[5] ~= "" then
      local bad = r[5] == "OUT OF SPEC"
      text(math.max(x + 6, 150), y, r[5], bad and C.red or (sel and C.lgrey or C.grey))
    end
  end
  -- a scroll mark on the right edge
  local h = 100 * VISIBLE // #list
  screen.rect(238, 11 + (100 - h) * (first - 1) // math.max(1, #list - VISIBLE), 2, h, C.grey, true)
  screen.rect(0, 111, 240, 1, C.dim, true)
  local dr = drain()
  local x = text(2, 114, "DRAIN", C.lgrey)
  x = text(x + 6, 114, dr and string.format("%.2f mV/min", dr) or "wait 1 min", C.cyan)
  text(x + 6, 114, string.format("%d:%02d", sinceS() // 60, sinceS() % 60), C.grey)
  local t = imuTemp and string.format("IMU %.1fC", imuTemp) or "IMU -C"
  text(238 - 6 * #t, 114, t, C.white)
end

local GX, GY, GW, GH = 0, 44, N, 62   -- graph box
local BX, BY, BR = 202, 72, 26         -- bubble level

local function drawGraph()
  local base = s.graph == "acc" and 0 or 3
  local cols = { C.red, C.green, C.cyan }
  screen.rect(GX, GY, GW, GH, C.dim, false)
  if ringN < 2 then return end
  -- Scale: centred on each axis's mean (so gravity doesn't hide the noise),
  -- spanning the largest swing, at least 0.02 g or 1 deg/s.
  local span = base == 0 and 0.02 or 1
  local means = {}
  for a = 1, 3 do
    local r, sum = ring[base + a], 0
    for k = 0, ringN - 1 do sum = sum + r[(ringAt - k - 1) % N + 1] end
    means[a] = sum / ringN
    for k = 0, ringN - 1 do
      span = math.max(span, math.abs(r[(ringAt - k - 1) % N + 1] - means[a]))
    end
  end
  local mid, half = GY + GH // 2, GH // 2 - 2
  screen.rect(GX + 1, mid, GW - 2, 1, C.navy, true)
  for a = 1, 3 do
    local r, prevY = ring[base + a], nil
    for k = ringN - 1, 0, -1 do
      local v = r[(ringAt - k - 1) % N + 1]
      local x = GX + GW - 1 - k
      local y = mid - math.floor((v - means[a]) / span * half + 0.5)
      if prevY then screen.line(x - 1, prevY, x, y, cols[a]) end
      prevY = y
    end
  end
  local lbl = base == 0 and string.format("\241%.0fmg", span * 1000) or string.format("\241%.1f\248/s", span)
  text(GX + 2, GY + 2, lbl, C.grey)
  text(GX + 2, GY + GH - 9, s.graph == "acc" and "ACCEL" or "GYRO", C.grey)
end

local function drawBubble()
  screen.circle(BX, BY, BR, C.dim, false)
  screen.circle(BX, BY, BR // 3, C.dim, false)
  screen.rect(BX - BR, BY, 2 * BR + 1, 1, C.navy, true)
  screen.rect(BX, BY - BR, 1, 2 * BR + 1, C.navy, true)
  text(BX + BR + 3, BY - 3, "X", C.grey)
  text(BX + 4, BY - BR - 8, "Y", C.grey)
  -- The bubble goes to the high side: full radius at 0.5 g (30 deg).
  local dx = math.max(-1, math.min(1, last[1] / 0.5))
  local dy = math.max(-1, math.min(1, last[2] / 0.5))
  local level = math.abs(last[1]) < 0.009 and math.abs(last[2]) < 0.009 -- within ~0.5 deg
  screen.circle(BX + math.floor(dx * (BR - 4) + 0.5), BY - math.floor(dy * (BR - 4) + 0.5), 4,
    level and C.green or C.yellow, true)
end

local function drawLive()
  local function axes(y, label, a, fmt, unit)
    local x = text(2, y, label, C.lgrey)
    for k = 0, 2 do x = text(x + 6, y, string.format(fmt, last[a + k]), ({ C.red, C.green, C.cyan })[k + 1]) end
    text(x + 6, y, unit, C.grey)
  end
  axes(12, "A", 1, "%+7.3f", s.acc and "g" or "g OFF")
  axes(21, "G", 4, "%+7.2f", s.gyro and "\248/s" or "\248/s OFF")
  local x = text(2, 30, "SD", C.lgrey)
  if noise then
    x = text(x + 6, 30, string.format("%.1f %.1f %.1fmg", noise[1] * 1000, noise[2] * 1000, noise[3] * 1000), C.white)
    text(x + 6, 30, string.format("%.2f %.2f %.2f", noise[4], noise[5], noise[6]), C.white)
  else
    text(x + 6, 30, string.format("keep still: %d/%d", ringN, NOISE_N), C.grey)
  end
  drawGraph()
  drawBubble()
  local p, r = tiltDeg(last[1], last[2], last[3])
  text(161, BY + BR + 2, string.format("P%+5.1f R%+5.1f", p, r), C.white)
  local y = 109
  x = text(2, y, imuTemp and string.format("%.1fC", imuTemp) or "-C", C.white)
  x = text(x + 6, y, "NEW", C.lgrey)
  x = text(x + 6, y, freshRate .. "/s", C.white)
  x = text(x + 6, y, "BUS", C.lgrey)
  x = text(x + 6, y, string.format("%.1fms", busMs()), C.white)
  x = text(x + 6, y, "KEYS", C.lgrey)
  text(x + 6, y, keyCount .. " " .. lastKey, C.white)
  y = 117
  if s.steps or s.motion then
    x = text(2, y, "STEPS " .. steps, C.white)
    text(x + 6, y, "MOVE " .. moves .. " STILL " .. stills .. " " .. lastEvent, C.white)
  else
    local dr = drain()
    x = text(2, y, "DRAIN", C.lgrey)
    text(x + 6, y, dr and string.format("%.2f mV/min", dr) or "wait 1 min", C.cyan)
  end
end

local HELP = {
  "Tab: SET / LIVE / HELP. Letters work",
  "on every page. \24\25 pick, \27\26 change.",
  "a/g accel/gyro on  r perf  h gyro mode",
  "1q 2w 3e accel: rate, range, filter",
  "4t 5y 6u gyro: rate, range, filter",
  "p power save (low-power modes need it)",
  "s steps  m motion  7/i reads per frame",
  "v graph  l limit break  k key beeps",
  "SD: noise of the last 64 reads (keep",
  "still). Drain restarts at each change.",
  "Del reset  Enter log row (and each 60s)",
  "Fn+Esc leaves; the sensor goes back",
  "to its boot settings.",
}

local function drawHelp()
  for k, line in ipairs(HELP) do text(4, 3 + (k - 1) * 10, line, k == 1 and C.yellow or C.white) end
end

local function drawScreen(now)
  screen.clear(C.black)
  if page == "help" then
    drawHelp()
    return
  end
  header(now)
  if page == "set" then drawSet() else drawLive() end
  footer()
end

-- keys ----------------------------------------------------------------------------

-- The rows of the SET page, in order: what left (-1) and right (+1) do.
local ITEMS = {
  function() toggle("acc", "power") end,
  function(d) change("aodr", 1, #AODR, d, "acc") end,
  function(d) change("arange", 1, #ARANGE, d, "acc") end,
  function(d) change("abwp", 0, 7, d, "acc") end,
  function() toggle("aperf", "acc") end,
  function() toggle("gyro", "power") end,
  function(d) change("godr", 1, #GODR, d, "gyro") end,
  function(d) change("grange", 1, #GRANGE, d, "gyro") end,
  function(d) change("gbwp", 0, 3, d, "gyro") end,
  function(d) change("gmode", 1, #GMODES, d, "gyro") end,
  function() toggle("ps", "power") end,
  function() setFeature("steps", "steps") end,
  function() setFeature("motion", "motion") end,
  function(d)
    local n = s.poll + d
    if n < 1 or n > #POLLS then buzz(); return end
    s.poll = n
    blip((n - 1) / (#POLLS - 1))
  end,
  function() s.graph = s.graph == "acc" and "gyro" or "acc"; toggled(s.graph == "gyro") end,
  toggleLimit,
  function() s.sound = not s.sound; sound.tone(s.sound and 900 or 600, 60) end,
}

-- shortcut -> { row, direction }
local SHORTCUTS = {
  a = { 1, 1 }, ["1"] = { 2, 1 }, q = { 2, -1 }, ["2"] = { 3, 1 }, w = { 3, -1 },
  ["3"] = { 4, 1 }, e = { 4, -1 }, r = { 5, 1 }, g = { 6, 1 }, ["4"] = { 7, 1 }, t = { 7, -1 },
  ["5"] = { 8, 1 }, y = { 8, -1 }, ["6"] = { 9, 1 }, u = { 9, -1 }, h = { 10, 1 }, p = { 11, 1 },
  s = { 12, 1 }, m = { 13, 1 }, ["7"] = { 14, 1 }, i = { 14, -1 }, v = { 15, 1 }, l = { 16, 1 },
  k = { 17, 1 },
}

-- Arrow keys arrive as k.up.. with Fn, or as the plain ; . , / characters.
local ARROWS = { [";"] = "up", ["."] = "down", [","] = "left", ["/"] = "right" }

-- lifecycle -----------------------------------------------------------------------

function on_start()
  s = copy(D)
  screen.buffered(true)
  if not imu then
    screen.clear(C.black)
    text(4, 60, "IMU Lab needs firmware 0.20 or newer", C.white)
    screen.show()
    return
  end
  info = readBack()
  if not info then say("no motion sensor found", C.red) end
  for k, v in pairs(s) do D[k] = v end -- what the firmware set up is "default"
  D.poll, D.graph, D.limit, D.sound = 1, "acc", false, true
  settingChanged()
  logAt = sys.millis() + LOG_EVERY_MS
end

function on_key(k)
  if not imu then return end
  keyCount = keyCount + 1
  local c = k.char
  lastKey = c or (k.enter and "ent" or k.tab and "tab" or (k.backspace or k.delete) and "del"
    or k.up and "\24" or k.down and "\25" or k.left and "\27" or k.right and "\26" or "?")
  if k.backspace or k.delete then
    resetAll()
  elseif k.tab then
    page = page == "set" and "live" or (page == "live" and "help" or "set")
    beep(700, 15)
  elseif k.enter then
    writeRow("mark")
    say("log row " .. rows .. " written")
    beep(880, 200)
  else
    local arrow = k.up and "up" or k.down and "down" or k.left and "left" or k.right and "right"
      or (c and ARROWS[c])
    if page == "help" then page = "set" end
    if arrow == "up" or arrow == "down" then
      cursor = (cursor - 1 + (arrow == "up" and -1 or 1)) % #ITEMS + 1
      beep(700 + 30 * cursor, 15)
    elseif arrow then
      ITEMS[cursor](arrow == "right" and 1 or -1)
    elseif c then
      local sc = SHORTCUTS[c:lower()]
      if sc then
        cursor = sc[1]
        ITEMS[sc[1]](sc[2])
      end
    end
  end
  drawAt = 0 -- show the change at once
end

function on_frame(dt)
  if not imu then return end
  local now = sys.millis()
  poll()
  pollEvents()
  sample(now)
  if now >= logAt then writeRow("auto") end
  -- LIVE redraws every frame (the graph moves); SET four times a second.
  if page == "live" or now >= drawAt then
    drawScreen(now)
    screen.show()
    drawAt = now + 250
  end
end
