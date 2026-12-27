-- POWER: what the LED takes, worked out from its datasheet, and a test of what the
-- battery feels of it.

local P = { title = "POWER", foot = "SPC test|\27\26 dim|ENT log" }

-- The LED goes off and on, starting and ending off, HALVES times for HALF_MS. The
-- battery reading jumps by tens of mV, so each half is the average of about 60. Each
-- time on is held against the times off before and after it, so that the battery's
-- own slow drain cancels out.
local HALVES, HALF_MS, SETTLE_MS = 17, 2500, 400
local test

local function stop(done)
  busy, force = false, nil
  if not done then
    test = nil
    say("test stopped", C.orange)
    return
  end
  local n, sum, squares = 0, 0, 0
  for k = 2, HALVES - 1, 2 do
    local d = (test[k - 1] + test[k + 1]) / 2 - test[k]
    n, sum, squares = n + 1, sum + d, squares + d * d
  end
  test.drop = sum / n
  test.err = math.sqrt(math.max(0, squares / n - test.drop ^ 2) / (n - 1))
  test.k = nil
  result = test
  log("power_test")
  say("test done", C.green)
end

local function start()
  if s.scr < 255 then say("set SCREEN to 255 first (0)", C.orange); buzz(); return end
  local r, g, b = toSend(s.r, 1), toSend(s.g, 2), toSend(s.b, 3)
  if r + g + b == 0 then say("pick a color first", C.orange); buzz(); return end
  test = { k = 1, at = sys.millis(), sum = 0, n = 0, mA = milliamps(r, g, b) }
  busy, force = true, 0
end

function P.tick(now)
  if not (test and test.k) then return end
  local t = now - test.at
  if t >= SETTLE_MS then
    local v = batteryMv()
    if v then test.sum, test.n = test.sum + v, test.n + 1 end
  end
  if t < HALF_MS then return end
  if test.n == 0 then stop(false); say("no battery reading", C.red); return end
  test[test.k] = test.sum / test.n
  if test.k == HALVES then stop(true); return end
  test.k, test.at, test.sum, test.n = test.k + 1, now, 0, 0
  force = test.k % 2 == 0 and 1 or 0
end

function P.enter() test = result end
function P.leave() if test and test.k then stop(false) end end

local function drawTest()
  local lo, hi
  for k = 1, HALVES do
    if test[k] then lo, hi = math.min(lo or test[k], test[k]), math.max(hi or test[k], test[k]) end
  end
  text(text(2, 73, "LED on", C.yellow), 73, string.format(" and off at %.1f mA. Battery, mV", test.mA), C.lgrey)
  if lo then
    lo, hi = math.floor(lo - 0.5), math.ceil(hi + 0.5)
    for k = 1, HALVES do
      local x = 30 + (k - 1) * 12
      if k % 2 == 0 then screen.rect(x, 83, 12, 26, C.navy, true) end
      if test[k] then
        local y = 107 - math.floor((test[k] - lo) * 23 / (hi - lo))
        screen.rect(x, y, 12, 2, k % 2 == 0 and C.yellow or C.lgrey, true)
      end
    end
    text(2, 83, tostring(hi), C.grey)
    text(2, 101, tostring(lo), C.grey)
  end
  rule(111)
  if test.k then
    local left = (HALVES - test.k + 1) * HALF_MS // 1000
    text(2, 114, "Testing, " .. left .. " s left. Space stops it.", C.orange)
    return
  end
  local clear = test.drop > 2 * test.err
  local x = pair(2, 114, "DROP", string.format("%.1f mV", test.drop), C.cyan)
  x = text(x - 2, 114, string.format("\241%.1f", test.err), C.lgrey) + 8
  text(x, 114, clear and "clear" or "too small to tell", clear and C.green or C.orange)
end

function P.draw()
  local r, g, b = toSend(s.r, 1), toSend(s.g, 2), toSend(s.b, 3)
  local mA = milliamps(r, g, b)
  local big = string.format("%.1f", mA)
  screen.text(2, 13, big, C.cyan, 3)
  local x = 8 + #big * 18
  text(x, 13, "mA for the LED", C.white)
  text(x, 23, "calculated", C.grey)
  pair(172, 13, "MOST", 3 * MA .. " mA")
  pair(172, 23, "NOW ", string.format("%.0f %%", mA / (3 * MA) * 100))
  screen.rect(1, 37, 238, 10, C.dim)
  x = 2
  for k, v in ipairs { r, g, b } do
    local w = math.floor(v * 236 / 765 + 0.5)
    if w > 0 then screen.rect(x, 38, math.min(w, 238 - x), 8, CHIP[k], true) end
    x = x + w
  end
  for k = 0, 3 do text(k == 0 and 2 or 236 * k // 3 - 10, 50, tostring(k * MA), C.grey) end
  x = pair(2, 60, "R", string.format("%.1f", r * MA / 255), CHIP[1])
  x = pair(x, 60, "G", string.format("%.1f", g * MA / 255), CHIP[2])
  x = pair(x, 60, "B", string.format("%.1f", b * MA / 255), CHIP[3])
  local mv = batteryAvg()
  pair(x + 6, 60, "BATTERY", mv and string.format("%.2fV", mv / 1000) or "-")
  rule(70)
  if test then drawTest(); return end
  text(2, 75, "How much does the battery feel it?", C.white)
  text(2, 86, "Space turns the LED on and off for 43 s", C.lgrey)
  text(2, 95, "and compares the battery voltage. Keep", C.lgrey)
  text(2, 104, "your hands off the keys, and USB out.", C.lgrey)
end

function P.key(_, c, arrow)
  if c == " " then
    if busy then stop(false) else start() end
  elseif arrow then
    press(arrow, "val", (arrow == "right" or arrow == "up") and 1 or -1)
  end
  return c == " " or arrow
end

return P
