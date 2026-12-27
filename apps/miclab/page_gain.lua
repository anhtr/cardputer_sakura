-- GAIN: the quietest and the loudest sound each microphone gain can take.

local P = { title = "GAIN", foot = "SPC test|m use|ENT log", every = 250 }

local MIC_MAX = 123 -- dB: the microphone itself distorts from here (its datasheet)
local test = result  -- { k, at, was, listening, [1..11] = {floor, clip}, best }

local function startTest()
  if s.auto or s.gate >= 0 then say("switch auto gain and gate off", C.orange); buzz(); return end
  if beeps then say("switch key beeps off (k)", C.orange); return end -- they stop the microphone
  if st.state ~= "listening" then say("the microphone is off", C.orange); return end
  test = nil
  local was = s.gain
  if not push("gain", 0) then return end
  busy = true -- main.lua lets no setting change until it is over
  test = { k = 1, was = was, at = sys.millis() + 350 }
end

local function endTest(done)
  local was, t = test.was, test
  t.k, busy = nil, false
  push("gain", was)
  if not done then test = nil; say("test stopped", C.orange); return end
  t.best = 1
  for k = 1, 11 do if t[k][2] >= 105 then t.best = k end end
  result = t -- kept for the next visit
  say("test done", C.green)
end

-- One gain a second: 0.35 s to settle, 0.7 s to listen.
function P.tick(now)
  if not (test and test.k) or now < test.at then return end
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
  log("gain_test", v)
  if test.k == 11 then endTest(true); return end
  local k = test.k
  busy = false -- so that push() lets this through
  local ok = push("gain", k * 3)
  busy = true
  test.k, test.listening, test.at = k + 1, nil, now + 350
  if not ok then endTest(false) end
end

function P.draw()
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

function P.key(_, c)
  if c == " " then
    if test and test.k then endTest(false) else startTest() end
  elseif c == "m" then
    if test and test.best then push("gain", (test.best - 1) * 3) end
  else
    return false
  end
  return true
end

function P.leave() if test and test.k then endTest(false) end end
P.reset = function() test, result, busy = nil, nil, false end

return P
