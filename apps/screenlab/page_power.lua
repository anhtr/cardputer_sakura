-- POWER: what does it cost the battery? Two ways of running the screen, by turns, while
-- the battery's voltage is read. The more current they take, the lower it is.

local P = { title = "POWER", foot = "\27\26 what|SPC test", every = 250 }

-- As in LED Lab: the battery reading jumps by tens of mV, so each half is the average of
-- about 60, and each costly half is held against the cheap ones before and after it,
-- so that the battery's own slow drain cancels out. The first and the last are cheap.
local HALVES, HALF_MS, SETTLE_MS = 17, 2500, 400

-- What is compared: its name, the costly way, the cheap way, and how to switch.
local WHAT = {
  { "LIGHT", "this light", "the dimmest", function(costly, mine)
    if costly then light { mode = mine.mode, duty = mine.duty } else light { mode = "pwm", duty = floorDuty() } end
  end },
  { "REFRESH", "119 Hz", "39 Hz", function(costly) lcd.frame_rate(costly and 0 or 31) end,
    function() lcd.frame_rate(s.rate) end },
  { "IDLE", "all colors", "8 colors", function(costly) lcd.idle(not costly) end, function() lcd.idle(s.idle) end },
  { "SLEEP", "panel awake", "asleep", function(costly) lcd.sleep(not costly) end, function() lcd.sleep(s.sleep) end },
  { "DATA", "always sending", "still", function() end },
}
local what, test, mine = 1, nil, nil -- the test that runs, and the settings from before it

-- Puts everything back. With `why` it was stopped early.
local function stop(why)
  if not test then return end
  test = nil
  unstash(mine)
  mine = nil
  if WHAT[what][5] then WHAT[what][5]() end
  P.foot, P.every = "\27\26 what|SPC test", 250
  if why then say(why, C.orange) end
end

local function finish()
  local n, sum, squares = 0, 0, 0
  for k = 2, HALVES - 1, 2 do
    local d = (test[k - 1] + test[k + 1]) / 2 - test[k]
    n, sum, squares = n + 1, sum + d, squares + d * d
  end
  local done = {}
  for k = 1, HALVES do done[k] = test[k] end
  done.drop = sum / n
  done.err = math.sqrt(math.max(0, squares / n - done.drop ^ 2) / (n - 1))
  results[what] = done
  stop()
  log("power_test", WHAT[what][1]:lower(), done.drop, done.err)
  say("test done", C.green)
  beep(880, 200)
end

local function half(k)
  test.k, test.at, test.sum, test.n = k, sys.millis(), 0, 0
  WHAT[what][4](k % 2 == 0, mine)
end

local function start()
  if what == 1 and (s.mode == "low" or s.mode == "pwm" and s.duty <= floorDuty()) then
    say("set a brighter DUTY first (3)", C.orange); buzz(); return
  end
  if s.sleep or not s.disp then say("the panel is off (d, f)", C.orange); buzz(); return end
  if not mayFlip() then return end
  mine, test = stash(), {}
  P.foot, P.every = "SPC stop", 60000 -- drawn once a half: sending pictures costs too
  half(1)
end

function P.tick(now)
  if not test then return end
  local t = now - test.at
  if t >= SETTLE_MS then
    local v = sys.battery_mv and sys.battery_mv() or 0
    if v > 0 and v <= 5000 then test.sum, test.n = test.sum + v, test.n + 1 end
  end
  if WHAT[what][1] == "DATA" and test.k % 2 == 0 then screen.show() end
  if t < HALF_MS then return end
  if test.n == 0 then stop("no battery reading"); return true end
  test[test.k] = test.sum / test.n
  if test.k == HALVES then finish() else half(test.k + 1) end
  return true
end

local function drawChart(t)
  local lo, hi
  for k = 1, HALVES do
    if t[k] then lo, hi = math.min(lo or t[k], t[k]), math.max(hi or t[k], t[k]) end
  end
  if not lo then return end
  lo, hi = math.floor(lo - 0.5), math.ceil(hi + 0.5)
  for k = 1, HALVES do
    local x = 30 + (k - 1) * 12
    if k % 2 == 0 then screen.rect(x, 50, 12, 58, C.navy, true) end
    if t[k] then
      screen.rect(x, 105 - math.floor((t[k] - lo) * 53 / (hi - lo)), 12, 2, k % 2 == 0 and C.yellow or C.lgrey, true)
    end
  end
  text(2, 52, tostring(hi), C.grey)
  text(2, 100, tostring(lo), C.grey)
end

function P.draw()
  local w, r = WHAT[what], results[what]
  text(2, 13, "What does it cost the battery?", C.white)
  local x = 2
  for k, v in ipairs(WHAT) do
    if k == what then x = tag(x, 26, v[1], C.yellow) + 8 else x = text(x, 26, v[1], C.lgrey) + 9 end
  end
  x = text(2, 39, w[2], C.yellow)
  text(x, 39, " and " .. w[3] .. ((test or r) and ", in turn, mV" or ", in turn"), C.lgrey)
  if test or r then drawChart(test or r)
  else
    text(2, 56, "Space tries the two by turns for 43 s", C.lgrey)
    text(2, 66, "and compares the battery's voltage.", C.lgrey)
    text(2, 82, "Take USB out, press nothing, and", C.lgrey)
    text(2, 92, "leave the screen on.", C.lgrey)
  end
  rule(111)
  if test then
    text(2, 114, "Testing, " .. math.ceil((HALVES - test.k + 1) * HALF_MS / 1000) .. " s left. Space stops it.", C.orange)
  elseif r then
    local clear = math.abs(r.drop) > 2 * r.err
    x = pair(2, 114, "DROP", string.format("%.1f mV", r.drop), C.cyan)
    x = text(x - 2, 114, string.format("\241%.1f", r.err), C.lgrey) + 8
    text(x, 114, clear and "clear" or "too small to tell", clear and C.green or C.orange)
  end
end

function P.key(k, c, arrow)
  if c == " " or k.space then
    if not test then start() elseif mayFlip() then stop("test stopped") end
  elseif arrow then
    if test then say("the test is running", C.orange); buzz()
    else
      what = (what - 1 + ((arrow == "right" or arrow == "down") and 1 or -1)) % #WHAT + 1
      beep(700, 15)
    end
  elseif k.enter and test then buzz() -- writing a row would disturb it
  else return false end
  return true
end

function P.leave() stop() end

return P
