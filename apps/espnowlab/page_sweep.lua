-- SWEEP: every speed on the air, from slow to fast, with 20 pings and a half-second speed test
-- each. Slow ones reach further, fast ones carry more: this shows which is best here.

local P = { title = "SWEEP", foot = "SPC start|ENT log" }

local COUNT, HALF_MS = 20, 500
local LOST_OK = 5  -- %
local mine, at     -- the speed from before; the step that runs

-- A step: { lost pings %, average ms, KB/s or false, lost in the speed test % }
local function works(r) return r[1] <= LOST_OK and r[3] and r[4] <= LOST_OK end

local function best()
  local found
  for k, r in ipairs(sweep or {}) do if works(r) and (not found or r[3] > sweep[found][3]) then found = k end end
  return found
end

local function stop(why)
  if not busy then return end
  stopTest()
  busy, P.foot, s.rate = false, "SPC start|ENT log", mine
  if why then say(why, C.orange) end
end

local step
local function stepDone(r)
  sweep[at] = r
  redraw()
  log("sweep", r)
  if at < #RATES then step(at + 1); return end
  stop()
  local b = best()
  say(b and "best here: " .. RATES[b]:gsub("n", "") .. " Mbit/s" or "nothing works here", b and C.green or C.orange)
  beep(880, 200)
end

function step(n)
  at, s.rate = n, n
  pings(COUNT, function(p)
    if p.loss >= 50 then stepDone { p.loss, p.avg, false, 100 }; return end
    burst(HALF_MS, function(f) stepDone { p.loss, p.avg, f and f.kbps or false, f and f.loss or 100 } end)
  end)
end

local function start()
  if testRuns() then return end
  if not linked(peer()) then failed("sweep", "nobody answers"); return end
  mine, sweep, busy, P.foot = s.rate, {}, true, "SPC stop"
  beep(1200)
  step(1)
end

function P.draw()
  for x, str in pairs { [2] = "Mbit/s", [50] = "LOST", [86] = "PING", [130] = "KB/s" } do text(x, 13, str, C.lgrey) end
  local b, top = best(), 1
  for _, r in ipairs(sweep or {}) do top = math.max(top, r[3] or 0) end
  for k = 1, #RATES do
    local y, r = 14 + k * 9, sweep and sweep[k]
    if k == b and not busy then box(0, y - 1, 240, 9, C.dim) end
    text(2, y, (RATES[k]:gsub("n", "")), r and C.cyan or C.grey)
    if r then
      local color = works(r) and C.white or C.orange
      text(50, y, r[1] .. "%", color)
      text(86, y, r[2] and string.format("%.1f", r[2]) or "-", color)
      if r[3] then
        text(130, y, string.format("%.0f", r[3]), color)
        box(160, y + 1, 1 + math.floor(r[3] * 76 / top), 5, works(r) and C.green or C.orange)
      else text(130, y, "failed", C.red) end
    elseif busy and k == at then text(50, y, progress() or "...", C.yellow) end
  end
  text(2, 115, busy and "Leave both where they are." or b and "Best here: " .. RATES[b]:gsub("n", "") .. " Mbit/s"
    or sweep and "Nothing worked. Go closer." or "Tries every speed, about 20 s.", b and not busy and C.green or C.lgrey)
end

function P.key(k, c)
  if c == " " or k.space then if busy then stop("stopped") else start() end return true end
  if busy and not (k.backspace or k.delete) then
    say("the test is running", C.orange)
    buzz()
    return true
  end
end

function P.leave() stop() end

return P
