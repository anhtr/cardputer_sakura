-- POWER: what does it cost the battery? Two ways of running the radio, by turns, while the
-- battery's voltage is read. The more current they take, the lower it is.

local P = { title = "POWER", foot = "\24\25 what|SPC test" }

-- As in LED Lab and Screen Lab: the battery reading jumps by tens of mV, so each half is
-- the average of about 60, and each costly half is held against the cheap ones before and
-- after it, so that the battery's own slow drain cancels out. The first and the last are cheap.
local HALF_MS, SETTLE_MS, JOIN_MS = 2500, 400, 20000

local function use(name, list, v) for k, x in ipairs(list) do if x == v then setRadio(name, k) end end end

-- What is compared: its name, the costly way and the cheap way, how to switch, whether the
-- radio sends pings then ("both", or "costly"), and how many halves if not 17.
local WHAT = {
  { "SAVE", "none, not min", function(costly) use("ps", PSS, costly and "none" or "min") end },
  { "SAVE", "min, not max", function(costly) use("ps", PSS, costly and "min" or "max") end },
  { "TX POWER", "20 dBm, not 2", function(costly) setRadio("tx", costly and #TXS or 1) end, "both" },
  { "PINGS", "all the time", function() end, "costly" },
  { "RADIO", "on, not off", function(costly, was)
    switchRadio(costly)
    putBack = { tx = was.tx, ps = was.ps }
  end, nil, 9 },
}
local IDS = { "save_none_min", "save_min_max", "tx_20_2", "pings", "radio" } -- in the log
local what, test, mine = 1, nil, nil -- the picked line; the test that runs; the settings from before it

local function stop(why)
  if not test then return end
  test, busy, P.foot = nil, false, "\24\25 what|SPC test"
  if what == 5 then
    putBack = nil
    if info.on then applyRadio(mine)
    elseif switchRadio(true) then putBack = mine end -- once it is on
  else
    applyRadio { tx = mine.tx, ps = mine.ps }
  end
  if why then say(why, C.orange) end
end

local function finish()
  local n, sum, squares = 0, 0, 0
  for k = 2, test.halves - 1, 2 do
    local d = (test[k - 1] + test[k + 1]) / 2 - test[k]
    n, sum, squares = n + 1, sum + d, squares + d * d
  end
  local drop = sum / n
  local err = math.sqrt(math.max(0, squares / n - drop ^ 2) / (n - 1))
  results[what] = { drop, err }
  stop()
  if log("power_test", IDS[what], drop, err) then say("test done", C.green) end
  beep(880, 200)
end

local function half(k)
  test.k, test.at, test.sum, test.n = k, sys.millis(), 0, 0
  WHAT[what][3](k % 2 == 0, mine)
end

local function start()
  if not info.connected then failed("test", "not connected"); return end
  mine = { tx = s.tx, ps = s.ps, listen = s.listen, proto = s.proto, bw = s.bw }
  test, busy, P.foot = { halves = WHAT[what][5] or 17 }, true, "SPC stop"
  beep(1200)
  half(1)
end

function P.tick(now)
  if not test then return end
  local costly, w = test.k % 2 == 0, WHAT[what]
  if not info.connected and (what ~= 5 or costly) then
    if what ~= 5 then stop("the link was lost")
    elseif now - test.at > JOIN_MS then stop("could not join")
    else test.wait = now end
    return
  end
  if test.wait then -- joined just now: the clock of this half starts here
    test.at, test.wait = now + 600, nil
  end
  if w[4] == "both" or w[4] == "costly" and costly then wifi.ping(nil, 200) end
  local t = now - test.at
  if t >= SETTLE_MS then
    local v = sys.battery_mv() or 0
    if v > 0 and v < 5000 then test.sum, test.n = test.sum + v, test.n + 1 end
  end
  if t < HALF_MS then return end
  if test.n == 0 then stop("no battery reading"); return end
  test[test.k] = test.sum / test.n
  if test.k == test.halves then finish() else half(test.k + 1) end
end

function P.draw()
  text(2, 13, "What does it cost the battery?", C.white)
  text(202, 13, "mV", C.lgrey)
  local top = 2
  for _, r in pairs(results) do top = math.max(top, r[1]) end
  for k, w in ipairs(WHAT) do
    local y, r, here = 13 + k * 15, results[k], k == what
    if here then box(0, y - 2, 240, 13, C.dim) end
    text(2, y, w[1], here and C.yellow or C.lgrey)
    text(56, y, w[2], here and C.white or C.lgrey)
    if test and here then text(142, y, "testing", C.orange)
    elseif r then
      local clear = math.abs(r[1]) > 2 * r[2]
      box(142, y, 1 + math.floor(math.max(0, r[1]) * 44 / top), 7, clear and C.green or C.grey)
      local str = string.format("%.1f", r[1])
      text(text(191, y, str, clear and C.cyan or C.lgrey), y, string.format("\241%.1f", r[2]):sub(1, 8 - #str), C.lgrey)
    end
  end
  rule(104)
  if test then
    text(2, 107, "Testing, about " .. math.ceil((test.halves - test.k + 1) * (what == 5 and 3500 or HALF_MS) / 1000) .. " s left.", C.orange)
    text(2, 116, "Space stops it.", C.orange)
  elseif results[what] then
    local r = results[what]
    text(2, 107, math.abs(r[1]) <= 2 * r[2] and "Too small to tell." or r[1] > 0 and "It pulls the voltage down by that much."
      or "The other way costs more.", C.lgrey)
    text(2, 116, "Bigger is thirstier.", C.lgrey)
  else
    text(2, 107, "Space tries both ways by turns, 45 s.", C.lgrey)
    text(2, 116, "Take USB out, and press nothing.", C.lgrey)
  end
end

function P.key(k, c, arrow)
  if c == " " or k.space then
    if test then stop("test stopped") else start() end
    return true
  end
  if test then return waits(k) end
  if arrow == "up" or arrow == "down" then
    what = (what - 1 + (arrow == "down" and 1 or -1)) % #WHAT + 1
    beep(700, 15)
    return true
  end
end

function P.leave() stop("test stopped") end

return P
