-- SWEEP: the lowest transmit power that still works here. From 20 dBm down, 20 pings and a
-- small download at each step, until one fails. If not even the first download works, the
-- radio is not to blame, and the pings decide alone.

local P = { title = "SWEEP", foot = "SPC start|ENT log" }

local SETTLE_MS = 400
local LOST_OK = 5 -- % of the pings: one of 20
local mine, at, times -- the power from before the test; when this step began; its pings

-- A step: { place in TXS, lost %, average ms, jitter ms, KB/s or false }. sweep.alone says why
-- the pings are alone.
local function works(r) return r[2] <= LOST_OK and (r[5] or sweep.alone) end

local function lowest()
  local best
  for _, r in ipairs(sweep) do
    if not works(r) then break end
    best = r[1]
  end
  return best
end

local function stop(why)
  if not busy then return end
  busy, P.foot = false, "SPC start|ENT log"
  if info.on and mine ~= s.tx then setRadio("tx", mine) end
  if why then say(why, C.orange) end
end

local function step(n)
  if not setRadio("tx", n) then stop(); return end
  at, times = sys.millis(), {}
end

local function start()
  if not info.connected then failed("sweep", "not connected"); return end
  mine, sweep, busy, P.foot = s.tx, {}, true, "SPC stop"
  beep(1200)
  step(#TXS)
end

function P.tick(now)
  if not busy or now - at < SETTLE_MS then return end
  redraw()
  if #times < PINGS then
    times[#times + 1] = wifi.ping(nil, 300) or false
    return
  end
  -- The download blocks for a second or two, so the pings show first.
  ping = sumUp(times)
  local r = { s.tx, ping.loss, ping.avg, ping.jitter, false }
  speed = nil
  if ping.loss < 50 and not sweep.alone then
    local ok, err = download(LOAD_BYTES)
    if ok then r[5] = speed.kbps
    elseif #sweep == 0 and works { r[1], r[2], 0, 0, true } then sweep.alone = err end
  end
  sweep[#sweep + 1] = r
  local ok = log("sweep")
  if s.tx > 1 and ping.loss < 50 and (r[5] or sweep.alone) then step(s.tx - 1); return end
  stop(ok and nil or "log: SD card error")
  local best = lowest()
  if ok then say(best and "done" or "nothing works here", best and C.green or C.orange) end
  beep(880, 200)
end

function P.draw()
  text(2, 13, "dBm", C.lgrey)
  text(40, 13, "LOST", C.lgrey)
  text(80, 13, "PING", C.lgrey)
  text(128, 13, "JITTER", C.lgrey)
  text(178, 13, "KB/s", C.lgrey)
  local best, top = sweep and lowest(), 1
  for _, r in ipairs(sweep or {}) do top = math.max(top, r[5] or 0) end
  for k = 1, #TXS do
    local n, y = #TXS + 1 - k, 14 + k * 8
    local r = sweep and sweep[k]
    if n == best then box(0, y, 240, 8, C.dim) end
    text(2, y, string.format("%g", TXS[n]), r and C.cyan or C.grey)
    if r then
      local color = works(r) and C.white or C.orange
      text(40, y, r[2] .. "%", color)
      text(80, y, r[3] and string.format("%.1f", r[3]) or "-", color)
      text(128, y, r[4] and string.format("%.1f", r[4]) or "-", color)
      if r[5] then
        box(178, y + 1, 1 + math.floor(r[5] * 34 / top), 5, C.green)
        text(216, y, string.format("%.0f", math.min(r[5], 9999)), C.lgrey)
      elseif sweep.alone then text(178, y, "-", C.grey)
      else text(178, y, "failed", C.red) end
    elseif busy and k == #sweep + 1 then
      text(40, y, #times < PINGS and "ping " .. #times .. " of " .. PINGS or "downloading", C.orange)
    end
  end
  rule(111)
  if sweep and sweep.alone and (busy or best) then
    text(2, 114, busy and "Pings only: " .. sweep.alone:sub(1, 28) or string.format("BY PING ALONE %g dBm (%s)", TXS[best], sweep.alone:sub(1, 14)), C.orange)
  elseif busy then text(2, 114, "Goes down until it fails. SPC stops it.", C.orange)
  elseif best then text(text(2, 114, "LOWEST THAT WORKS HERE", C.lgrey) + 6, 114, string.format("%g dBm", TXS[best]), C.green)
  elseif sweep then text(2, 114, "Nothing worked. Move closer, and again.", C.orange)
  else text(2, 114, "How low can you go here? About 30 s.", C.lgrey) end
end

function P.key(k, c)
  if c == " " or k.space then
    if busy then stop("test stopped") else start() end
    return true
  end
  return busy and waits(k)
end

function P.leave() stop("test stopped") end

return P
