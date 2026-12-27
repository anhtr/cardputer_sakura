-- Mic Lab
-- version: 0.1
-- category: hardware
-- Try the built-in microphone by hand: the audio chip's settings on keys, how
-- loud it is, the wave, its spectrum, what each gain can hear, the raw samples and
-- registers, and short recordings to listen to (ADR 0042).
--
-- Tab switches pages: SET, LEVEL, WAVE, SPECTRUM, WATERFALL, GAIN, RAW, REC,
-- HELP. On SET, up/down pick a row and left/right change it (Fn or the plain
-- ; . , / keys). The letter keys are shortcuts that work on every page and move
-- the cursor to their row:
--   1 / q  microphone gain           2 / w  scale (the chip's coarse gain)
--   3 / e  volume (its fine gain)    4 / r  samples per second
--   h      low cut                   5 / t, 6 / y  its two chip values
--   a      auto gain                 7 / u, 8 / i, 9 / o  its limits and speed
--   g      noise gate                b      how long it waits
--   l      low power                 f      A-weighting or flat
--   c / v  match a real sound meter  k      key beeps
--   Space  microphone off and on (GAIN: the test; REC: record)
--   z      starts MAX, AVG, MIN and the red marks over
--   Del    reset everything          Enter  write a log row
-- On REC: Space records and stops, Enter plays and stops, n plays quiet clips
-- louder or as they are, Del erases one clip, z all. Both ask first.
--
-- Loudness is worked out, not measured: the microphone gives -38 dBV at 94 dB, the
-- chip is full at 1 V, so dB = dBFS + 132 - gain. MATCH corrects it.
--
-- The speaker and the microphone share pins, so a key beep or a clip stops the
-- microphone, and it needs about a second to come back.
--
-- Log rows (Enter, the gain test, and every 60 s) hold numbers, never sound. They
-- go to log_b<boot>.csv in the app's data folder, which file sync uploads. Clips go to
-- /mic_clips on the SD card, which it doesn't.

local C = {
  white = screen.WHITE, black = screen.BLACK, navy = screen.NAVY,
  yellow = screen.rgb(255, 255, 0), red = screen.rgb(255, 64, 64), orange = screen.rgb(255, 165, 0),
  grey = screen.rgb(128, 128, 128), lgrey = screen.rgb(170, 170, 170), green = screen.rgb(64, 224, 96),
  darkred = screen.rgb(72, 16, 16), dim = screen.rgb(73, 73, 85), cyan = screen.rgb(0, 255, 255),
  pink = screen.rgb(255, 130, 200), blue = screen.rgb(110, 170, 255),
}

local D = { gain = 24, scale = 24, volume = 0, rate = 16000, low_cut = true, cut1 = 12, cut2 = 10, auto = false,
  auto_max = 11, auto_min = 7, auto_step = 5, gate = -1, gate_wait = 0, low_power = false }
local RATES = { 8000, 11025, 16000, 22050, 32000, 44100, 48000 }
local AUTO_DB = { -30.1, -24.1, -20.6, -18.1, -16.1, -14.5, -13.2, -12.0, -11.0, -10.1, -9.3, -8.5, -7.8, -7.2, -6.6, -6.0 }
local GATE_DB = { -96, -90, -84, -78, -72, -66, -60, -54, -51, -48, -45, -42, -39, -36, -33, -30 }
local MIC_MAX = 123       -- dB: the microphone itself distorts from here (its datasheet)
local LOG_EVERY_MS = 60000
local MAX_VOLUME = 80     -- %: the small speaker can't take all of it for long (issue #53)
local BANDS, ROWS, COLS, HIST = 72, 86, 104, 118

local page = "set"
local ORDER = { "set", "level", "wave", "spec", "fall", "gain", "raw", "rec", "help" }
local TITLES = { set = "SET", level = "LEVEL", wave = "WAVE", spec = "SPECTRUM", fall = "WATERFALL", gain = "GAIN",
  raw = "RAW", rec = "REC" }
local cursor = 1
local msg, msgColor, msgUntil = "", C.white, 0
local on, why = false, ""
local s, st, lv = D, { state = "off", name = "", error = "" }, nil
local cal, weight, beeps = 0, true, false
local clipped = 0
local hist, hAt, hSum, hN, hNext = {}, 0, 0, 0, 0
local vmin, vmax, vsum, vn = nil, nil, 0, 0
local every = 1           -- WAVE: samples per dot
local spec, hold = nil, {}
local mark = 12           -- SPECTRUM: the marked band, from 0
local fall, fAt, fTimes, floorDb = {}, 0, {}, -92
local test = nil          -- GAIN: { k, at, phase, gain, [1..11] = {floor, clip}, best }
local clips, nClips, clipKb, sel, env = {}, 0, 0, 1, nil
local louder, volume, ask = true, 60, nil
local logName = "log_b" .. tostring(sys.boot or 0) .. ".csv"
local rows, logAt, readAt, drawAt = 0, 0, 0, 0

-- sound and messages --------------------------------------------------------------

local function beep(freq, ms) if beeps then sound.tone(freq, ms or 30) end end
local function buzz() beep(160, 120) end

local function say(text, color)
  msg, msgColor, msgUntil = text, color or C.white, sys.millis() + 4000
end

-- settings ------------------------------------------------------------------------

local function zero()
  hist, hAt, hSum, hN, hNext = {}, 0, 0, 0, 0
  vmin, vmax, vsum, vn, clipped = nil, nil, 0, 0, 0
  hold, fall, fAt, fTimes = {}, {}, 0, {}
end

local function push(name, value)
  if test and test.k then say("the test is running", C.orange); return false end
  local ok, err = mic.set(name, value)
  if not ok then
    say(name .. ": " .. tostring(err), C.red)
    buzz()
    return false
  end
  s = mic.settings()
  hold = {}
  if name == "rate" then fall, fAt, fTimes = {}, 0, {} end -- its scale is another one now
  if name ~= "gate" and name ~= "gate_wait" then hist, hAt = {}, 0 end
  beep(700)
  return true
end

local function step(name, d, by, lo, hi)
  local v = math.max(lo, math.min(hi, s[name] + d * by))
  if v == s[name] then buzz() else push(name, v) end
end

local function changeRate(d)
  for k, r in ipairs(RATES) do
    if r == s.rate then
      if RATES[k + d] then push("rate", RATES[k + d]) else buzz() end
      return
    end
  end
end

-- All gains together; the chip's scale is made for 24 dB, so that counts as none.
local function totalGain() return s.gain + s.scale - 24 + s.volume end
-- The loudness of a level, or nil while the chip changes the gain by itself.
local function loudness(dbfs) return not s.auto and dbfs + 132 - totalGain() + cal or nil end

local function start()
  local ok, err = mic.start()
  on, why = ok and true or false, tostring(err or "")
  if on then
    s, st = mic.settings(), mic.status()
    sound.volume(volume * 255 // 100)
  end
  lv, spec, test = nil, nil, nil
  zero()
end

local function resetAll()
  mic.stop()
  cal, weight, every, mark, floorDb = 0, true, 1, 12, -92
  start()
  if on then say("reset") end
end

-- log -----------------------------------------------------------------------------

local HEAD = "boot,uptime_ms,utc,why,rate_hz,gain_db,scale_db,volume_db,low_cut,cut1,cut2,auto,auto_max,auto_min,auto_step,"
  .. "gate,gate_wait,low_power,match_db,state,loud_db,weighting,rms_dbfs,peak_dbfs,offset,clipped,lost,tone_hz,tone_dbfs,"
  .. "battery_mv\n"

-- True once the row is on the card. `l` is a reading as from mic.level().
local function writeRow(why_, l)
  logAt = sys.millis() + LOG_EVERY_MS
  if not storage.exists(logName) and not storage.write(logName, HEAD) then
    say("log: SD card error", C.red)
    return false
  end
  local function f(fmt, v) return v and string.format(fmt, v) or "" end
  local function b(v) return v and 1 or 0 end
  local hz, db = mic.tone()
  l = l or {}
  local loud = l.rms and loudness(weight and l.weighted or l.rms)
  local fields = { sys.boot or 0, sys.millis(), sys.utc and sys.utc() or "", why_, s.rate, s.gain, s.scale, f("%.1f", s.volume),
    b(s.low_cut), s.cut1, s.cut2, b(s.auto), AUTO_DB[s.auto_max + 1], AUTO_DB[s.auto_min + 1], 2 << s.auto_step,
    GATE_DB[s.gate + 1] or "off", s.gate_wait, b(s.low_power), cal, st.state, f("%.1f", loud), weight and "A" or "flat",
    f("%.1f", l.rms), f("%.1f", l.peak), f("%.1f", l.offset), clipped, st.lost or 0, f("%.0f", hz), f("%.1f", db),
    sys.battery_mv and sys.battery_mv() or "" }
  for k, v in ipairs(fields) do fields[k] = tostring(v) end
  if not storage.append(logName, table.concat(fields, ",") .. "\n") then
    say("log: SD card error", C.red)
    return false
  end
  rows = rows + 1
  return true
end

-- clips ---------------------------------------------------------------------------

local function loadClips(name)
  clips, nClips, clipKb = mic.clips()
  sel = math.max(1, math.min(sel, #clips))
  for k, c in ipairs(clips) do if c.name == name then sel = k end end
  env = clips[sel] and mic.envelope(clips[sel].name)
end

local function pick(d)
  if #clips == 0 then return end
  sel = (sel - 1 + d) % #clips + 1
  env = mic.envelope(clips[sel].name)
end

local function boost(c) return louder and math.max(0, math.min(48, math.floor(-1 - c.peak))) or 0 end

local function play()
  local c = clips[sel]
  if not c then return end
  local ok, err = mic.play(c.name, boost(c))
  if ok then msgUntil = 0 else say(tostring(err), C.red) end
  st = mic.status()
end

local function record()
  local ok, err = mic.record()
  if ok then msgUntil = 0 else say(err == "starting" and "the mic needs a second" or tostring(err), C.orange) end
  st = mic.status()
end

local function endRecord(erase)
  local name = st.name
  local ok, err = mic.record(false, erase)
  if not ok then say(tostring(err), C.red) elseif erase then say("thrown away", C.orange) else say("saved", C.green) end
  st = mic.status()
  loadClips(name)
end

-- readings ------------------------------------------------------------------------

local function takeLevel(now)
  local v = mic.level()
  if not v then return end
  lv = v
  clipped = clipped + v.clipped
  local loud = loudness(weight and v.weighted or v.rms)
  v.loud = loud
  if not loud then return end
  local power = 10 ^ (loud / 10)
  vmin, vmax = math.min(vmin or loud, loud), math.max(vmax or loud, loud)
  vsum, vn = vsum + power, vn + 1
  hSum, hN = hSum + power, hN + 1
  if now >= hNext then
    hNext = now + 60000 // HIST
    hAt = hAt % HIST + 1
    hist[hAt] = math.floor(100 * math.log(hSum / hN, 10))
    hSum, hN = 0, 0
  end
end

local function takeSpectrum()
  spec = mic.spectrum(BANDS)
  if not spec then return end
  for b = 1, BANDS do
    local v = spec:byte(b)
    if v > (hold[b] or 0) then hold[b] = v end
  end
end

local function takeColumn(now)
  if st.state ~= "listening" then return end
  local col = mic.spectrum(ROWS)
  if not col then return end
  fAt = fAt % COLS + 1
  fall[fAt], fTimes[fAt] = col, now
end

local function startTest()
  if s.auto or s.gate >= 0 then say("switch auto gain and gate off", C.orange); buzz(); return end
  if beeps then say("switch key beeps off (k)", C.orange); return end -- they stop the microphone
  if st.state ~= "listening" then say("the microphone is off", C.orange); return end
  test = nil
  local was = s.gain
  if not push("gain", 0) then return end
  test = { k = 1, was = was, at = sys.millis() + 350 }
end

local function endTest(done)
  local was, t = test.was, test
  t.k = nil
  push("gain", was)
  if not done then test = nil; say("test stopped", C.orange); return end
  t.best = 1
  for k = 1, 11 do if t[k][2] >= 105 then t.best = k end end
  say("test done", C.green)
end

-- One gain a second: 0.35 s to settle, 0.7 s to listen.
local function runTest(now)
  if now < test.at then return end
  if not test.listening then
    mic.level() -- what came in while it settled
    test.listening, test.at = true, now + 700
    return
  end
  local v = mic.level()
  if not v then endTest(false); return end
  lv, v.loud = v, loudness(weight and v.weighted or v.rms)
  -- Full at the chip's input or in its numbers, whichever comes first.
  local top = 132 + cal - math.max(s.gain, totalGain())
  test[test.k] = { v.loud, math.min(MIC_MAX, top) }
  writeRow("gain_test", v)
  if test.k == 11 then endTest(true); return end
  local k = test.k
  test.k = nil -- so that push() lets this through
  local ok = push("gain", k * 3)
  test.k, test.listening, test.at = k + 1, nil, now + 350
  if not ok then endTest(false) end
end

local function read(now)
  local was = st.state
  st = mic.status()
  if was == "recording" and st.state ~= "recording" then -- ended by itself
    say(st.error ~= "" and st.error or "10 s: saved", st.error ~= "" and C.red or C.green)
    loadClips(st.name)
  elseif was ~= st.state and st.error ~= "" then
    say(st.error, C.red)
  end
  if st.state == "listening" or st.state == "recording" then takeLevel(now) end
  if page == "spec" and st.state == "listening" then takeSpectrum() end
end

-- drawing (Font0 is 6 x 8; 40 characters a line) -------------------------------------

local function text(x, y, str, color)
  screen.text(x, y, str, color, 1)
  return x + #str * 6
end

local function tag(x, y, str, bg)
  screen.rect(x, y - 1, #str * 6 + 1, 9, bg, true)
  text(x + 1, y, str, C.black)
  return x + #str * 6 + 1
end

local function pair(x, y, label, value, color)
  x = text(x, y, label, C.lgrey)
  return text(x + 6, y, value, color or C.white) + 8
end

local function rule(y) screen.rect(0, y, 240, 1, C.dim, true) end
local function onOff(v) return v and "on" or "off" end
local function khz(rate) return string.format("%gk", rate / 1000) end
local function kiloHz(hz) return hz < 1 and "0" or string.format("%.3gk", hz / 1000) end

local function stateText()
  if st.state == "recording" then return "RECORDING", C.red end
  if st.state == "playing" or st.state == "paused" then return "MIC OFF", C.orange end
  if st.state == "starting" then return "starting", C.orange end
  if st.silent then return "NO SOUND FROM CHIP", C.red end
  if s.auto then return "auto gain " .. khz(s.rate), C.green end
  local loud = lv and lv.loud
  return string.format("%s dB%s %+gdB %s", loud and string.format("%.0f", loud) or "-", weight and "A" or "", totalGain(), khz(s.rate)), C.green
end

local function header(now)
  screen.rect(0, 0, 240, 10, C.navy, true)
  local x = text(2, 1, "MIC", C.white)
  text(x + 6, 1, TITLES[page], C.yellow)
  local right, color = stateText()
  if now < msgUntil then right, color = msg:sub(1, 36), msgColor end
  x = 238 - 6 * #right
  screen.rect(x - 13, 0, 253 - x, 10, C.navy, true) -- a long message goes over the title
  text(x, 1, right, color)
  local off = st.state == "playing" or st.state == "paused"
  screen.circle(x - 7, 4, 3, off and C.grey or C.red, true)
end

-- What the keys do, per page: key and word, a "!" before a red key.
local FOOT = {
  set = "\24\25 pick|\27\26 set|ENT log", level = "z zero|SPC hold|ENT log", wave = "\27\26 time|SPC hold",
  spec = "\27\26 mark|z zero|SPC hold", fall = "\24\25 color|SPC hold", gain = "SPC test|m use|ENT log", raw = "SPC hold|ENT log",
  rec = "SPC rec|ENT play|!DEL erase|!z all", empty = "SPC record", recording = "SPC stop and save|!DEL throw away",
  playing = "ENT stop|\27\26 volume|\24\25 other clip",
}

local function footer()
  screen.rect(0, 125, 240, 10, C.darkred, true)
  local list = FOOT[page]
  if page == "rec" then list = FOOT[st.state] or (#clips == 0 and FOOT.empty) or list else list = "!DEL reset|" .. list end
  if page ~= "rec" or not FOOT[st.state] then list = list .. "|TAB page" end
  local x = 2
  for red, key, word in list:gmatch("(!?)([^| !]+) ([^|]+)") do
    x = tag(x, 126, key, red == "" and C.yellow or C.red)
    x = text(x + 3, 126, word, C.white) + 4
  end
end

-- The rows of the SET page, one a line (text takes less memory than tables):
-- shortcut keys|label|setting|step|lowest|highest|note
local ITEMS = [[
1q|MIC GAIN|gain|3|0|30|amp, 3 dB steps
2w|SCALE|scale|6|0|42|chip, 6 dB step
3e|VOLUME|volume|0.5|-95.5|32|chip, 0.5 dB
4r|RATE|rate|1|1|7|
h|LOW CUT|low_cut||||removes rumble
5t|CUT ST 1|cut1|1|0|31|chip value 0-31
6y|CUT ST 2|cut2|1|0|31|chip value 0-31
a|AUTO GAIN|auto||||chip sets level
7u|AUTO MAX|auto_max|1|0|15|loudest target
8i|AUTO MIN|auto_min|1|0|15|quietest target
9o|AUTO STEP|auto_step|1|0|15|samples/0.25 dB
g|GATE|gate|1|-1|15|mute if quieter
b|GATE WAIT|gate_wait|1|0|15|before muting
l|LOW POWER|low_power||||amp and ADC
f|WEIGHTING|weight||||A: like the ear
cv|MATCH|cal|1|-30|30|to a real meter
k|SOUND|beeps||||beeps stop mic
]]
local ITEM = "([^|\n]+)|([^|]+)|([^|]+)|([^|]*)|([^|]*)|([^|]*)|([^\n]*)\n"
local N_ITEMS = 17

-- What a row shows, and whether that is not the default.
local function shown(name)
  local v = s[name]
  if name == "weight" then return weight and "A" or "flat", not weight
  elseif name == "cal" then return string.format("%+d dB", cal), cal ~= 0
  elseif name == "beeps" then return onOff(beeps), beeps end
  local t
  if type(v) == "boolean" then t = onOff(v)
  elseif name == "rate" then t = v .. " Hz"
  elseif name == "volume" then t = string.format("%+.1f dB", v)
  elseif name == "auto_max" or name == "auto_min" then t = string.format("%.1f dB", AUTO_DB[v + 1])
  elseif name == "auto_step" then t = tostring(2 << v)
  elseif name == "gate" then t = v < 0 and "off" or GATE_DB[v + 1] .. " dB"
  elseif name == "gate_wait" then t = (v + 1) * 2048 * 1000 // s.rate .. " ms"
  elseif name:sub(1, 3) == "cut" then t = tostring(v)
  else t = v .. " dB" end
  return t, v ~= D[name]
end

local VISIBLE = 10

local function drawSet()
  local first, n = math.max(1, math.min(cursor - VISIBLE // 2, N_ITEMS - VISIBLE + 1)), 0
  for keys, label, name, _, _, _, note in ITEMS:gmatch(ITEM) do
    n = n + 1
    if n >= first and n < first + VISIBLE then
      local y, here = 12 + (n - first) * 10, n == cursor
      local value, changed = shown(name)
      if here then screen.rect(0, y - 1, 240, 9, C.dim, true) end
      text(2, y, #keys == 2 and keys:sub(1, 1) .. "/" .. keys:sub(2) or keys, C.yellow)
      text(26, y, label, here and C.white or C.lgrey)
      text(92, y, value, changed and C.orange or C.white)
      if name == "rate" then note = string.format("hears to %.3gk", s.rate / 2000) end
      text(146, y, note, here and C.lgrey or C.grey)
    end
  end
  local h = 100 * VISIBLE // N_ITEMS
  screen.rect(238, 11 + (100 - h) * (first - 1) // (N_ITEMS - VISIBLE), 2, h, C.grey, true)
  rule(111)
  local x = pair(2, 114, "LOUD", lv and lv.loud and string.format("%.0fdB", lv.loud) or "-", C.cyan)
  x = pair(x, 114, "PEAK", lv and string.format("%.0fdBFS", lv.peak) or "-")
  pair(x, 114, "CLIPPED", tostring(clipped), clipped > 0 and C.red or C.white)
end

local WORDS = { { 30, "very quiet" }, { 45, "a quiet room" }, { 58, "a busy room" }, { 70, "talking nearby" },
  { 85, "loud" }, { 999, "very loud" } }

-- The microphone has nothing to show: says why.
local function drawNothing(y)
  screen.text(18, y, st.state == "starting" and "Starting..." or st.state == "paused" and "Microphone off" or "No reading", C.lgrey, 2)
  if st.state == "paused" then text(18, y + 24, "Space switches it on.", C.white) end
end

local function drawLevel()
  if not lv then drawNothing(50); return end
  local loud = lv.loud
  screen.text(2, 13, loud and string.format("%.1f", loud) or "auto", C.cyan, 4)
  text(102, 15, loud and (weight and "dBA" or "dB") or "gain on:", C.white)
  text(102, 25, loud and "about" or "no loudness", C.grey)
  for _, w in ipairs(WORDS) do
    if loud and loud < w[1] then text(102, 35, w[2], C.lgrey); break end
  end
  local avg = vn > 0 and 10 * math.log(vsum / vn, 10)
  for k, r in ipairs { { "MAX", vmax or false }, { "AVG", avg }, { "MIN", vmin or false } } do
    text(192, 3 + k * 10, r[1], C.lgrey)
    text(216, 3 + k * 10, r[2] and string.format("%4.0f", r[2]) or "   -", C.white)
  end
  -- The chip's own scale: 0 dBFS is where it clips.
  local function px(db) return math.floor(2 + math.max(0, math.min(96, db + 96)) * 236 / 96) end
  screen.rect(1, 48, 238, 10, C.dim)
  local x, amber, red = px(lv.rms), px(-20), px(-6)
  screen.rect(2, 49, math.min(x, amber) - 2, 8, C.green, true)
  if x > amber then screen.rect(amber, 49, math.min(x, red) - amber, 8, C.orange, true) end
  if x > red then screen.rect(red, 49, x - red, 8, C.red, true) end
  screen.rect(math.min(236, px(lv.peak)), 49, 2, 8, C.white, true)
  for db = -80, -20, 20 do
    screen.line(px(db), 58, px(db), 60, C.grey)
    text(px(db) - 9, 62, tostring(db), C.grey)
  end
  text(222, 62, "0", C.grey)
  text(2, 62, "dBFS", C.grey)
  local n = pair(2, 73, "PEAK", string.format("%.1f", lv.peak))
  n = pair(n, 73, "ROOM LEFT", string.format("%.0f dB", -lv.peak), lv.peak > -6 and C.orange or C.green)
  pair(n, 73, "CLIPPED", tostring(clipped), clipped > 0 and C.red or C.white)
  -- The last minute.
  rule(83)
  for db = 40, 80, 20 do
    local y = 123 - (db - 30) * 38 // 60
    screen.line(16, y, 239, y, C.navy)
    text(2, y - 3, tostring(db), C.grey)
  end
  local px0, py0
  for k = 1, HIST do
    local v = hist[(hAt + k - 1) % HIST + 1]
    if v then
      local gx = 239 - (HIST - k) * 223 // HIST
      local gy = math.max(85, math.min(123, 123 - (v - 300) * 38 // 600))
      if px0 then screen.line(px0, py0, gx, gy, C.cyan) end
      px0, py0 = gx, gy
    end
  end
end

local NOTES = { "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B" }
local function note(hz)
  local n = 69 + 12 * math.log(hz / 440, 2)
  local k = math.floor(n + 0.5)
  return string.format("%s%d %+dc", NOTES[k % 12 + 1], k // 12 - 1, math.floor((n - k) * 100 + 0.5))
end

local function drawWave()
  local top, half = 12, 44
  local mid = top + half
  for k = 1, 9 do screen.line(k * 24, top, k * 24, top + 2 * half, C.navy) end
  for k = 0, 4 do screen.line(0, top + k * 22, 239, top + k * 22, k == 2 and C.dim or C.navy) end
  local w = mic.wave(240, every, true)
  if not w or not lv then drawNothing(46); return end
  local pk = 1
  for k = 1, #w, 2 do pk = math.max(pk, math.abs((string.unpack("<i2", w, k)))) end
  local full = 16
  while full < pk do full = full * 2 end
  local last
  for x = 0, 239 do
    local y = mid - math.floor(string.unpack("<i2", w, 2 * x + 1) * half / full + 0.5)
    if last then screen.line(x - 1, last, x, y, C.green) end
    last = y
  end
  text(2, top + 2, "+" .. full, C.grey)
  text(2, top + 79, "-" .. full, C.grey)
  local t = string.format("%.3g ms/div", 24000 * every / s.rate)
  text(238 - #t * 6, top + 79, t, C.grey)
  local x = pair(2, 104, "LOW", tostring(lv.lo))
  x = pair(x, 104, "HIGH", tostring(lv.hi))
  pair(x, 104, "OFFSET", string.format("%+.0f", lv.offset))
  local hz = mic.tone()
  x = pair(2, 114, "TONE", hz and string.format("%.0f Hz", hz) or "-", C.yellow)
  x = pair(x, 114, "NOTE", hz and note(hz) or "-")
  pair(x, 114, "CLIP", tostring(clipped), clipped > 0 and C.red or C.white)
end

local function db(byte) return byte / 2 - 127.5 end

local function drawSpectrum()
  local top, bot, x0 = 13, 92, 22
  local function y(byte) return bot - math.max(0, byte - 55) * (bot - top) // 200 end -- -100 to 0 dBFS
  for v = -80, -20, 20 do
    screen.line(x0, y(255 + 2 * v), 239, y(255 + 2 * v), C.navy)
    text(0, y(255 + 2 * v) - 3, tostring(-v), C.grey)
  end
  if not spec then drawNothing(40); return end
  for b = 0, BANDS - 1 do
    local v, x = spec:byte(b + 1), x0 + b * 3
    local here = b == mark
    if here then screen.line(x, top, x, bot, C.dim) end
    screen.rect(x, y(v), 2, bot - y(v), here and C.yellow or C.green, true)
    screen.rect(x, y(hold[b + 1] or 0) - 1, 2, 1, C.red, true)
  end
  screen.line(x0, bot, 239, bot, C.dim)
  for k = 0, 4 do
    local t = kiloHz(k * s.rate / 8)
    text(math.min(240 - #t * 6, x0 + k * 54 - (k > 0 and #t * 3 or 0)), 95, t, C.grey)
  end
  local hz, level = mic.tone()
  local x = pair(2, 105, "LOUDEST", hz and string.format("%.0f Hz", hz) or "-", C.yellow)
  if hz then pair(x, 105, note(hz), string.format("%.0f dB", level)) end
  x = pair(2, 115, "MARK", string.format("%.0f Hz", (mark + 0.5) * s.rate / 2 / BANDS), C.yellow)
  x = pair(x, 115, "NOW", string.format("%.0f", db(spec:byte(mark + 1))))
  pair(x, 115, "MAX", string.format("%.0f dBFS", db(hold[mark + 1] or 0)), C.red)
end

local RAMP

local function drawFall(now)
  if not RAMP then
    RAMP = {}
    local stops = { { 0, 0, 0 }, { 0, 0, 120 }, { 80, 0, 170 }, { 220, 40, 90 }, { 255, 150, 0 }, { 255, 255, 80 }, { 255, 255, 255 } }
    for k = 0, 15 do
      local i = math.min(5, k * 6 // 15)
      local f, a, b = k * 6 / 15 - i, stops[i + 1], stops[i + 2]
      local function mix(n) return math.floor(a[n] + (b[n] - a[n]) * f) end
      RAMP[k] = screen.rgb(mix(1), mix(2), mix(3))
    end
  end
  local x0, bot, low = 24, 99, 255 + 2 * floorDb
  for c = 1, COLS do
    local col = fall[(fAt + c - 1) % COLS + 1]
    if col then
      -- Runs of one color in one go.
      local x, from, was = x0 + (c - 1) * 2, 1, nil
      for b = 1, ROWS + 1 do
        local v = b <= ROWS and math.max(0, math.min(15, (col:byte(b) - low) // 8)) or -1
        if v ~= was then
          if was and was > 0 then screen.rect(x, bot - b + 1, 2, b - from, RAMP[was], true) end
          from, was = b, v
        end
      end
    end
  end
  if fAt == 0 then drawNothing(40) end
  for k = 0, 4 do
    local y = bot - k * ROWS // 4
    screen.line(x0 - 3, y, x0 - 1, y, C.grey)
    text(0, math.max(12, y - 4), kiloHz(k * s.rate / 8):sub(1, 4), C.grey)
  end
  local oldest = fTimes[fAt % COLS + 1] or fTimes[1]
  if oldest then text(24, 102, string.format("%.1f s ago", (now - oldest) / 1000), C.grey) end
  text(214, 102, "now", C.grey)
  local x = text(2, 114, tostring(floorDb), C.lgrey) + 4
  for k = 0, 15 do screen.rect(x + k * 5, 113, 5, 8, RAMP[k], true) end
  x = text(x + 84, 114, floorDb + 60 .. " dBFS", C.lgrey)
  local hz = mic.tone()
  pair(x + 8, 114, "TONE", hz and string.format("%.0fHz", hz) or "-", C.yellow)
end

local function drawGain()
  if not test then
    screen.text(12, 16, "What can each", C.white, 2)
    screen.text(12, 34, "gain hear?", C.white, 2)
    text(12, 58, "Space listens at all 11 mic gains,", C.lgrey)
    text(12, 68, "from the noise it can't get under to", C.lgrey)
    text(12, 78, "the loudness where it clips.", C.lgrey)
    text(12, 96, "Keep quiet for 12 s.", C.orange)
    return
  end
  local function px(v) return 44 + math.floor((math.max(20, math.min(130, v)) - 20) * 176 / 110) end
  for v = 40, 120, 20 do
    screen.line(px(v), 21, px(v), 108, C.navy)
    text(px(v) - (v < 100 and 6 or 9), 12, tostring(v), C.grey)
  end
  text(2, 12, "GAIN", C.lgrey)
  text(224, 12, "dB", C.grey)
  for k = 1, 11 do
    local y, r, best = 21 + (k - 1) * 8, test[k], k == test.best
    if (k - 1) * 3 == s.gain then screen.rect(0, y - 1, 40, 8, C.dim, true) end
    text(2, y, string.format("%2d dB", (k - 1) * 3), best and C.yellow or C.white)
    if r then screen.rect(px(r[1]), y, math.max(1, px(r[2]) - px(r[1])), 6, best and C.yellow or C.green, true) end
  end
  rule(110)
  if test.best then
    local x = pair(2, 114, "BEST FOR TALK", (test.best - 1) * 3 .. " dB", C.yellow)
    text(x, 114, string.format("%.0f to %.0f dB", test[test.best][1], test[test.best][2]), C.white)
  else
    text(2, 114, "Listening. Keep quiet, please.", C.orange)
  end
end

local REGS = {
  { 0x14, function(v) return string.format("mic input, amp +%d dB", (v & 15) * 3) end },
  { 0x16, function(v) return string.format("scale +%d dB", (v & 7) * 6) end },
  { 0x17, function(v) return string.format("volume %+.1f dB", (v - 191) / 2) end },
  { 0x18, function(v) return "auto gain " .. onOff(v & 128 > 0) .. ", gate " .. onOff(v & 64 > 0) end },
  { 0x19, function(v) return string.format("auto %.1f to %.1f dB", AUTO_DB[(v & 15) + 1], AUTO_DB[(v >> 4) + 1]) end },
  { 0x1C, function(v) return "low cut " .. onOff(v & 32 > 0) .. ", EQ " .. onOff(v & 64 == 0) end },
}

local function drawRaw()
  text(2, 12, "SAMPLES, 16 bit", C.lgrey)
  text(184, 12, "newest 24", C.grey)
  local w = mic.wave(24)
  if w then
    for k = 0, 23 do
      local v = string.unpack("<i2", w, 2 * k + 1)
      text(2 + k % 6 * 40, 22 + k // 6 * 9, string.format("%6d", v), math.abs(v) >= 32700 and C.red or C.white)
    end
  else
    text(2, 34, st.state == "paused" and "microphone off" or "none yet", C.orange)
  end
  rule(58)
  local r, err = mic.registers(0x0E, 15)
  if not r then text(2, 70, "registers: " .. tostring(err), C.red); return end
  local function reg(a) return r:byte(a - 0x0D) end
  for k, d in ipairs(REGS) do
    local y, v = 52 + k * 9, reg(d[1])
    text(2, y, string.format("%02X", d[1]), C.yellow)
    text(20, y, string.format("%02X", v), C.white)
    text(40, y, d[2](v), C.lgrey)
  end
  local x = text(2, 115, string.format("0E %02X  0F %02X  1A %02X  1B %02X", reg(0x0E), reg(0x0F), reg(0x1A), reg(0x1B)), C.grey)
  pair(x + 10, 115, "LOST", tostring(st.lost or 0), (st.lost or 0) > 0 and C.orange or C.white)
end

-- The outline of a clip, 234 pixels for its `long` steps (at most 234). `at`: how
-- much of it was played, 0 to 1.
local function drawOutline(e, long, peak, at)
  screen.rect(1, 12, 238, 36, C.dim)
  if not e or #e == 0 then return end
  local top = math.max(1, 255 + math.floor(2 * peak)) -- fills the box, however quiet
  for x = 0, 233 do
    local v = e:byte(x * long // 234 + 1)
    if not v then break end
    local h = math.min(15, math.floor(15 * 10 ^ ((v - top) / 40) + 0.5))
    screen.line(3 + x, 30 - h, 3 + x, 30 + h, at and x > at * 234 and C.dim or C.green)
  end
end

local function clipGain(c) return c.auto and "auto" or string.format("%+gdB", c.gain) end

local function drawRecording()
  local e = mic.envelope()
  drawOutline(e, 234, st.peak or -60)
  local x = 3 + math.min(233, (st.ms or 0) * 234 // 10000)
  screen.line(x, 13, x, 46, C.red)
  screen.text(2, 54, string.format("%.1f s", (st.ms or 0) / 1000), C.red, 3)
  text(122, 54, st.name:gsub("%.wav$", ""), C.white)
  text(122, 64, "stops at 10 s", C.lgrey)
  x = pair(2, 86, "PEAK", string.format("%.0f dBFS", st.peak or -127))
  pair(x, 86, "CLIPPED", tostring(st.clipped or 0), (st.clipped or 0) > 0 and C.red or C.white)
  x = pair(2, 97, "MADE WITH", string.format("%s, %g kHz", s.auto and "auto" or string.format("%+g dB", totalGain()), s.rate / 1000))
  text(x, 97, (st.kb or 0) .. " KB", C.lgrey)
  text(2, 113, "Ask people before you record them.", C.orange)
end

local function drawRec()
  if st.state == "recording" then drawRecording(); return end
  if #clips == 0 then
    screen.text(18, 24, "No recordings", C.lgrey, 2)
    text(18, 52, "Space starts one, up to 10 s long.", C.white)
    text(18, 68, "Kept in /mic_clips on the SD card,", C.lgrey)
    text(18, 78, "never synced to GitHub.", C.green)
    text(18, 100, "Ask people before you record them.", C.orange)
    return
  end
  local c, playing = clips[sel], st.state == "playing"
  local at = playing and (st.total_ms or 0) > 0 and st.ms / st.total_ms or nil
  drawOutline(env, env and #env or 1, c.peak, at)
  if at then
    local x = 3 + math.floor(233 * at)
    screen.line(x, 13, x, 46, C.white)
  end
  text(2, 51, "CLIP", C.grey)
  text(68, 51, "LENGTH", C.grey)
  text(116, 51, "SIZE", C.grey)
  text(170, 51, "MADE WITH", C.grey)
  local first = math.max(1, math.min(sel - 2, #clips - 4))
  for n = 0, 4 do
    local r, y = clips[first + n], 61 + n * 10
    if not r then break end
    local here = first + n == sel
    if here then screen.rect(0, y - 1, 240, 9, C.dim, true) end
    local color = here and C.white or C.lgrey
    text(2, y, r.name:gsub("%.wav$", ""), here and playing and C.green or color)
    text(68, y, string.format("%4.1f s", r.ms / 1000), color)
    text(116, y, string.format("%3d KB", r.kb), color)
    text(170, y, r.rate > 0 and clipGain(r) .. " " .. khz(r.rate) or "unreadable", r.rate > 0 and color or C.red)
  end
  rule(111)
  if playing then
    local x = pair(2, 114, "PLAYING", string.format("%.1f of %.1f s", (st.ms or 0) / 1000, (st.total_ms or 0) / 1000), C.green)
    if boost(c) > 0 then x = text(x - 2, 114, string.format("+%ddB", boost(c)), C.yellow) + 6 end
    x = text(x, 114, "VOL", C.lgrey) + 4
    screen.rect(x, 114, 32, 7, C.dim)
    screen.rect(x + 1, 115, 30 * volume // MAX_VOLUME, 5, C.cyan, true)
  else
    local x = pair(2, 114, nClips == 1 and "CLIP" or "CLIPS", nClips .. ", " .. clipKb .. " KB")
    x = pair(x, 114, "PEAK", string.format("%.0f", c.peak))
    x = tag(x, 114, "n", C.yellow)
    text(x + 3, 114, louder and string.format("+%ddB", boost(c)) or "as is", C.white)
  end
  if not ask then return end
  screen.rect(14, 60, 212, 49, C.black, true)
  screen.rect(14, 60, 212, 49, C.red)
  screen.rect(15, 61, 210, 47, C.red)
  local one = ask == "one"
  text(24, 66, one and string.format("Erase %s (%.1f s)?", c.name:gsub("%.wav$", ""), c.ms / 1000)
    or string.format(nClips == 1 and "Erase the only clip (%d KB)?" or "Erase all clips (%d KB)?", clipKb), C.white)
  text(24, 78, (one or nClips == 1) and "It can't be brought back." or "They can't be brought back.", C.orange)
  local x = tag(24, 94, "ENT", C.red)
  x = text(x + 3, 94, one and "erase" or "erase all", C.white)
  x = tag(x + 8, 94, "any other key", C.yellow)
  text(x + 3, 94, "keep", C.white)
end

-- Keys sit in yellow boxes, as in the footer, and no two neighbors share a color.
local HELP_KEYS = "1q:mic gain:white 2w:scale:cyan 3e:volume:green 4r:rate:cyan h:low cut:green a:auto gain:white "
  .. "g:noise gate:green l:low power:white f:weighting:cyan cv:match:white SPC:mic off:orange ENT:log:green "
local HELP_NOTES = "cyan:dBFS:0 is where the chip clips|green:dB:loudness, calculated|pink:GAIN:Space, then quiet for 12 s|"
  .. "red:REC:the only page that saves sound|blue:PORT:the 3.5 mm port is output only|"
local HELP_PAGES = "SET:white LEVEL:cyan WAVE:green SPECTRUM:blue WATERFALL:orange GAIN:pink RAW:white REC:red"

local function drawHelp()
  local x, y, n = tag(2, 3, "TAB", C.yellow) + 5, 3, 0
  for name, color in HELP_PAGES:gmatch("(%u+):(%l+)") do
    if name == "WATERFALL" then x, y = 26, 13 end
    x = text(x, y, name, C[color]) + 8
  end
  rule(24)
  for key, what, color in HELP_KEYS:gmatch("(%w+):([%l ]+):(%l+) ") do
    y = 28 + n // 3 * 11
    text(tag(2 + n % 3 * 80, y, key, C.yellow) + 3, y, what, C[color])
    n = n + 1
  end
  rule(72)
  y = 76
  for color, name, what in HELP_NOTES:gmatch("(%l+):(%w+):([^|]+)|") do
    text(2, y, name, C[color])
    text(32, y, what, C.lgrey)
    y = y + 10
  end
  text(tag(2, 126, "Fn+Esc", C.red) + 4, 126, "leaves, and the mic goes off", C.white)
end

local function drawNone()
  screen.text(18, 14, "No microphone", C.red, 2)
  text(12, 44, "It didn't start:", C.lgrey)
  text(12, 56, why, C.orange)
  local x = tag(12, 108, "DEL", C.red)
  text(x + 4, 108, "try again", C.white)
end

local DRAW = { set = drawSet, level = drawLevel, wave = drawWave, spec = drawSpectrum, fall = drawFall, gain = drawGain,
  raw = drawRaw, rec = drawRec }

local function drawScreen(now)
  screen.clear(C.black)
  if page == "help" then drawHelp(); return end
  if not on then drawNone(); return end
  DRAW[page](now)
  header(now)
  footer()
end

-- keys ----------------------------------------------------------------------------

-- Changes row `n` of the SET page: down (-1) or up (1).
local function change(n, d)
  if test and test.k then say("the test is running", C.orange); return end
  local k, name, by, lo, hi = 0, nil, nil, nil, nil
  for _, _, name_, by_, lo_, hi_ in ITEMS:gmatch(ITEM) do
    k = k + 1
    if k == n then name, by, lo, hi = name_, tonumber(by_), tonumber(lo_), tonumber(hi_) end
  end
  if name == "weight" then weight = not weight; zero(); beep(700)
  elseif name == "cal" then cal = math.max(lo, math.min(hi, cal + d)); zero(); beep(700)
  elseif name == "beeps" then beeps = not beeps; beep(900, 60)
  elseif name == "rate" then changeRate(d)
  elseif by then step(name, d, by, lo, hi)
  else push(name, not s[name]) end
end

-- Arrow keys arrive as k.up.. with Fn, or as the plain ; . , / characters.
local ARROWS = { [";"] = "up", ["."] = "down", [","] = "left", ["/"] = "right" }

local function turnPage()
  for k, p in ipairs(ORDER) do
    if p == page then page = ORDER[k % #ORDER + 1]; break end
  end
  if test and test.k then endTest(false) end
  if page == "rec" then loadClips() end
  fall, fAt, fTimes = {}, 0, {} -- 11 KB, only needed there
  spec = nil
  beep(700, 15)
end

local function hold_()
  local pause = st.state ~= "paused"
  local ok, err = mic.pause(pause)
  if not ok then say(tostring(err), C.red) end
  if pause then lv, spec = nil, nil end
  st = mic.status()
end

-- The REC page's own keys. True if the key was one of them.
local function recKey(k, c, arrow)
  if ask then
    if k.enter then
      local n, err
      if ask == "one" then n, err = mic.erase(clips[sel].name) else n, err = mic.erase_all() end
      if n then say("erased", C.green) else say(tostring(err), C.red) end
      loadClips()
    end
    ask = nil
    return true
  end
  local del = k.backspace or k.delete
  if st.state == "recording" then
    if c == " " then endRecord(false) elseif del then endRecord(true) else say("recording", C.orange) end
    return true
  end
  if st.state == "playing" then
    if arrow == "left" or arrow == "right" then
      volume = math.max(0, math.min(MAX_VOLUME, volume + (arrow == "right" and 10 or -10)))
      sound.volume(volume * 255 // 100)
    elseif arrow then
      mic.play()
      pick(arrow == "up" and -1 or 1)
      play()
    else
      mic.play() -- any other key stops it
      st = mic.status()
      return not k.tab
    end
    return true
  end
  if c == " " then record()
  elseif k.enter then play()
  elseif del then if #clips > 0 then ask = "one" end
  elseif c == "z" then if #clips > 0 then ask = "all" end
  elseif c == "n" then louder = not louder
  elseif arrow then if arrow == "up" or arrow == "left" then pick(-1) else pick(1) end
  else return false end
  return true
end

-- lifecycle -----------------------------------------------------------------------

function on_start()
  screen.buffered(true)
  if not mic then
    screen.clear(C.black)
    text(4, 60, "Mic Lab needs firmware 0.24 or newer", C.white)
    screen.show()
    return
  end
  start()
  logAt = sys.millis() + LOG_EVERY_MS
end

function on_key(k)
  if not mic then return end
  drawAt = 0 -- show the change at once
  local c = k.char and k.char:lower()
  local arrow = k.up and "up" or k.down and "down" or k.left and "left" or k.right and "right" or (c and ARROWS[c])
  if on and page == "rec" and recKey(k, c, arrow) then return end
  if k.backspace or k.delete then resetAll(); return end
  if k.tab then turnPage(); return end
  if not on then return end
  if c == " " then
    if page ~= "gain" then hold_() elseif test and test.k then endTest(false) else startTest() end
  elseif k.enter then
    if writeRow("mark", lv) then
      say("log row " .. rows .. " written")
      beep(880, 200)
    end
  elseif arrow and page == "wave" then
    every = math.max(1, math.min(4, every + ((arrow == "right" or arrow == "up") and 1 or -1)))
  elseif arrow and page == "spec" then
    mark = (mark + ((arrow == "right" or arrow == "up") and 1 or -1)) % BANDS
  elseif arrow and page == "fall" then
    floorDb = math.max(-124, math.min(-60, floorDb + ((arrow == "right" or arrow == "up") and 4 or -4)))
  elseif arrow and page == "set" then
    if arrow == "up" or arrow == "down" then
      cursor = (cursor - 1 + (arrow == "up" and -1 or 1)) % N_ITEMS + 1
    else
      change(cursor, arrow == "right" and 1 or -1)
    end
  elseif c == "z" then
    zero()
    say("starts over")
  elseif c == "m" and page == "gain" then
    if test and test.best then push("gain", (test.best - 1) * 3) end
  elseif c and c:find("%w") then
    local n = 0
    for keys in ITEMS:gmatch(ITEM) do
      n = n + 1
      local at = keys:find(c, 1, true)
      if at then
        cursor = n
        if c == "g" then push("gate", s.gate < 0 and 6 or -1) -- on at -60 dB
        elseif c == "b" then push("gate_wait", (s.gate_wait + 1) % 16)
        else change(n, at == 1 and 1 or -1) end
      end
    end
  end
end

local EVERY = { set = 250, gain = 250, raw = 250, help = 1000, rec = 150 } -- ms between frames; the rest 100

function on_frame()
  if not mic then return end
  local now = sys.millis()
  if on then
    if test and test.k then runTest(now)
    elseif now >= readAt then
      readAt = now + 100
      read(now)
    end
    if page == "fall" then takeColumn(now) end
    if st.state == "listening" and lv and now >= logAt then writeRow("auto", lv) end
  end
  if now >= drawAt then
    drawScreen(now)
    screen.show()
    drawAt = now + (EVERY[page] or 100)
  end
end

function on_exit()
  if mic and on then mic.stop() end
end
