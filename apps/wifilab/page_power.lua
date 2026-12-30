-- POWER: what does it cost the battery? One start runs every test several times, with the
-- screen and all else that is not needed switched off. A test runs the radio two ways, by
-- turns, while the battery's voltage is read. The more current they take, the lower it is.

local P = { title = "POWER", foot = "\27\26 tries|SPC start" }

-- As in LED Lab and Screen Lab: the battery reading jumps by tens of mV, so each half is
-- the average of about 60, and each costly half is held against the cheap ones before and
-- after it, so that the battery's own slow drain cancels out. The first and the last are cheap.
-- When the link is lost, only those three start again, not the whole test.
-- The firmware logs a new radio setting 1 s after the change, so the reading starts later.
local HALF_MS, SETTLE_MS = 3300, 1300
local COUNT_MS, REST_MS = 3000, 15000 -- until it goes dark; for the battery to settle then
local JOIN_MS = 20000 -- RADIO's wait for the network
local AGAIN_MS, GONE_MS = 40000, 300000 -- without a link: until the radio restarts; until the run ends
local MAX_LOST = 6 -- a try that loses the link this often without one more reading is left out
local STEADY_MS = 2000 -- connected this long, so that joining again for a setting is over

local function use(name, list, v) for k, x in ipairs(list) do if x == v then setRadio(name, k) end end end

-- What is compared: its name, the costly way and the cheap way, how to switch, whether the
-- radio sends pings then ("both", or "costly"), and how many times it goes the costly way if not 8.
local WHAT = {
  { "SAVE", "none, not min", function(costly) use("ps", PSS, costly and "none" or "min") end },
  { "SAVE", "min, not max", function(costly) use("ps", PSS, costly and "min" or "max") end },
  { "TX POWER", "20 dBm, not 2", function(costly) setRadio("tx", costly and #TXS or 1) end, "both" },
  { "PINGS", "all the time", function() end, "costly" },
  { "RADIO", "on, not off", function(costly, was)
    switchRadio(costly)
    putBack = { tx = was.tx, ps = was.ps }
  end, nil, 4 },
}
local IDS = { "save_none_min", "save_min_max", "tx_20_2", "pings", "radio" } -- in the log
local TRIES = { 3, 5, 10 }
local line = 1
-- The run: { tries, at (when its phase began), phase, step (tests begun), what, up (since when
-- the link is there), again (when the radio was restarted for it), got (the results) }. Phases:
-- "count", "rest", "link" (waits for the network), "test".
local run
-- The try: { need, drops, lost (how often since the last drop), before and costly (the last halves' averages),
-- isCostly, at, sum, n (the half that runs) }.
local test
local mine -- the radio's settings from before the run

-- How far the average can be off, 95 times out of 100: this many standard errors, by the
-- number of tries less one (Student's t).
local T95 = { 12.7, 4.3, 3.18, 2.78, 2.57, 2.45, 2.36, 2.31, 2.26 }

-- A list's average, and its standard error (nil for a single value).
local function average(list)
  local n, sum, squares = #list, 0, 0
  for _, v in ipairs(list) do sum = sum + v end
  local avg = sum / n
  for _, v in ipairs(list) do squares = squares + (v - avg) ^ 2 end
  return avg, n > 1 and math.sqrt(squares / (n - 1) / n) or nil
end

-- A test's average over its tries, and how far off it can be.
local function result(r)
  local avg, err = average(r)
  return avg, err and err * T95[math.min(#r - 1, #T95)] or r.off
end

-- Off with all that the radio does not need, or back on. The GPS receiver on the LoRa cap
-- has no switch. The backlight goes first and comes last, so nothing half-done shows.
local function quiet(on)
  dark = on
  if on then
    backlight.gpio(false)
    lcd.sleep(true)
    if imu then imu.power(false, false, false, true) end
    if lora and lora.start() then lora.stop() end -- it idles from power-on until told to sleep
    cpu.freq(80) -- the lowest that Wi-Fi works with
  else
    cpu.default()
    if imu then imu.reset() end
    lcd.sleep(false)
    redraw()
    backlight.default()
  end
end

-- The radio as it was before the test.
local function restore()
  if run.what == 5 then
    putBack = nil
    if info.on then applyRadio(mine)
    elseif switchRadio(true) then putBack = mine end -- once it is on
  else
    applyRadio { tx = mine.tx, ps = mine.ps }
  end
end

local function phase(name) run.phase, run.at, run.up = name, sys.millis(), nil end

-- The run ends: `why` for the log, and what the page says if that is too early.
local function finish(why, early)
  if test then restore(); test = nil end
  local ok = true
  for k = 1, #WHAT do
    local r = run.got[k]
    if #r > 1 then
      local avg, err = average(r)
      ok = log("power_avg", IDS[k], avg, err, powerRuns, nil, #r) and ok
    end
  end
  ok = log("power_end", why, nil, nil, powerRuns) and ok
  if why == "link" then results = run.got end
  if results == run.got then results.early = early end
  if dark then quiet(false) end
  run, busy, P.foot = nil, false, "\27\26 tries|SPC start"
  if ok then say(early or "all tests done", early and C.orange or C.green) end
  beep(880, 600)
end

-- On to the next test. Each round starts with another one, so none always follows the same.
local function nextTest()
  test = nil
  run.step = run.step + 1
  local round, k = (run.step - 1) // #WHAT, (run.step - 1) % #WHAT
  if round >= run.tries then finish("done"); return end
  run.what = (round + k) % #WHAT + 1
  phase "link"
end

local function half(costly)
  test.isCostly, test.at, test.sum, test.n = costly, sys.millis(), 0, 0
  WHAT[run.what][3](costly, mine)
end

-- Starts a try, or goes on with one that lost the link.
local function begin()
  phase "test"
  test = test or { need = WHAT[run.what][5] or 8, drops = {}, lost = 0 }
  test.before, test.costly = nil, nil
  half(false)
end

local function linkLost()
  test.lost = test.lost + 1
  restore()
  if test.lost < MAX_LOST then phase "link"; return end
  local r = run.got[run.what]
  r.lost = r.lost + 1
  results = run.got
  log("power_lost", IDS[run.what], nil, nil, powerRuns)
  nextTest()
end

local function testDone()
  local drop, err = average(test.drops)
  local r = run.got[run.what]
  r[#r + 1], r.off = drop, err * T95[#test.drops - 1]
  results = run.got
  restore()
  log("power_test", IDS[run.what], drop, err, powerRuns, #r)
  nextTest()
end

-- A half is read: `mv` on average.
local function halfDone(mv)
  if test.isCostly then test.costly = mv; half(false); return end
  if test.costly then test.drops[#test.drops + 1], test.lost = (test.before + mv) / 2 - test.costly, 0 end
  test.before = mv
  if #test.drops == test.need then testDone() else half(true) end
end

local function start()
  if not info.connected then failed("test", "not connected"); return end
  mine = { tx = s.tx, ps = s.ps, listen = s.listen, proto = s.proto, bw = s.bw }
  run = { tries = TRIES[tries], step = 0, got = {} }
  for k = 1, #WHAT do run.got[k] = { lost = 0 } end
  powerRuns = powerRuns + 1
  busy, P.foot = true, "SPC stop"
  phase "count"
  beep(1200)
end

function P.tick(now)
  if not run then return end
  local t = now - run.at
  if run.phase == "count" then
    if t >= COUNT_MS then quiet(true); phase "rest" end
  elseif run.phase == "rest" then
    if t >= REST_MS then nextTest() end
  elseif run.phase == "link" then
    if info.connected then
      run.up, run.again = run.up or now, nil
      if now - run.up >= STEADY_MS then begin() end
      return
    end
    run.up = nil
    if t >= GONE_MS then finish("link", "the link was gone")
    elseif t >= AGAIN_MS and now - (run.again or 0) >= AGAIN_MS then
      run.again = now
      if switchRadio(false) and switchRadio(true) then putBack = mine end
    end
  else
    local costly, w = test.isCostly, WHAT[run.what]
    if not info.connected and (run.what ~= 5 or costly) then
      if run.what ~= 5 or now - test.at > JOIN_MS then linkLost() else test.wait = true end
      return
    end
    if test.wait then test.at, test.sum, test.n, test.wait = now, 0, 0, nil end -- joined just now: this half starts here
    if w[4] == "both" or w[4] == "costly" and costly then wifi.ping(nil, 200) end
    t = now - test.at
    if t >= SETTLE_MS then
      local v = sys.battery_mv() or 0
      if v > 0 and v < 5000 then test.sum, test.n = test.sum + v, test.n + 1 end
    end
    if t < HALF_MS then return end
    if test.n == 0 then finish("battery", "no battery reading"); return end
    halfDone(test.sum / test.n)
  end
end

function P.draw()
  if results.early then text(2, 13, "Early: " .. results.early, C.orange)
  else text(2, 13, "Battery drop in mV", C.white) end
  text(text(172, 13, "TRIES ", C.lgrey), 13, "\27" .. TRIES[tries] .. "\26", C.yellow)
  local top = 2
  for _, r in ipairs(results) do if #r > 0 then top = math.max(top, (average(r))) end end
  for k, w in ipairs(WHAT) do
    local y, r, here = 13 + k * 13, results[k], k == line
    if here then box(0, y - 2, 240, 12, C.dim) end
    text(2, y, w[1], here and C.yellow or C.lgrey)
    text(56, y, w[2], here and C.white or C.lgrey)
    if r and #r > 0 then
      local avg, off = result(r)
      local clear = math.abs(avg) > off
      box(142, y, 1 + math.floor(math.max(0, avg) * 44 / top), 7, clear and C.green or C.grey)
      local str = string.format("%.1f", avg)
      text(text(191, y, str, clear and C.cyan or C.lgrey), y, string.format("\241%.1f", off):sub(1, 8 - #str), C.lgrey)
    elseif r and r.lost > 0 then text(142, y, "link lost", C.orange) end
  end
  rule(91)
  local r = results[line]
  if run then
    text(2, 94, "Going dark. Take USB out now.", C.orange)
    text(2, 104, "It beeps when it is done.", C.lgrey)
    text(2, 114, "Any key stops it.", C.lgrey)
  elseif r and #r > 0 then
    local avg, off = result(r)
    text(2, 94, #r .. (#r == 1 and " try" or " tries") .. (r.lost > 0 and ", " .. r.lost .. " lost: " or ": ")
      .. (math.abs(avg) <= off and "too small to tell" or avg > 0 and "it costs more" or "it costs less"), C.white)
    for k, v in ipairs(r) do
      text(2 + (k - 1) % 5 * 48, 104 + (k - 1) // 5 * 10, string.format("%.1f", v), C.lgrey)
    end
  elseif r and r.lost > 0 then
    text(2, 94, "The link broke too often for this test.", C.white)
    text(2, 104, "Space runs all of them again.", C.lgrey)
  else
    text(2, 94, "Runs all five " .. TRIES[tries] .. " times, about " .. math.ceil(TRIES[tries] * 4.6 + 0.5) .. " min.", C.white)
    text(2, 104, "Take USB out. The screen goes dark, and", C.lgrey)
    text(2, 114, "it beeps when done. Any key stops it.", C.lgrey)
  end
end

function P.key(k, c, arrow)
  if run then finish("key", "a key was pressed"); return true end -- any key: nobody can see which does what
  if c == " " or k.space then start(); return true end
  if arrow == "up" or arrow == "down" then
    line = (line - 1 + (arrow == "down" and 1 or -1)) % #WHAT + 1
  elseif arrow then
    tries = math.max(1, math.min(#TRIES, tries + (arrow == "right" and 1 or -1)))
  else
    return false
  end
  beep(700, 15)
  return true
end

function P.leave() if run then finish("key", "a key was pressed") end end

return P
