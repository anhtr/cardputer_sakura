-- SET: every setting and test on a row. (The keys themselves are in main.lua.)

local P = { title = "SET", foot = "\24\25 pick|\27\26 set|ENT log" }

-- A row's value, whether it is not what the app starts with, and a note where the one in ITEMS isn't enough.
local function shown(name)
  local p = peer()
  if name == "beeps" then return onOff(beeps), not beeps
  elseif name == "acks" then return onOff(s.acks), not s.acks, not s.acks and "once, to all" or nil
  elseif name == "peer" then
    if not p then return "-", false, "looking..." end
    return p.name, false, not linked(p) and "out of reach" or #peers > 1 and peerAt .. " of " .. #peers or "it is there"
  elseif name == "ping" then
    if progress() and not speed and not ping then return "...", false, progress() end
    if not ping then return "-" end
    return ping.avg and string.format(ping.avg < 100 and "%.1f ms" or "%.0f ms", ping.avg) or "-", ping.lost > 0, ping.loss .. "% lost"
  elseif name == "speed" then
    if not speed then return "-" end
    return string.format("%.0f KB/s", speed.kbps), speed.lost > 0, speed.loss .. "% lost"
  elseif name == "tx" then return string.format("%g dBm", TXS[s.tx]), s.tx ~= D.tx
  elseif name == "rate" then return RATES[s.rate]:gsub("n", "") .. " Mbit/s", s.rate ~= D.rate, s.rate == 1 and "reaches furthest" or nil
  elseif name == "size" then return SIZES[s.size] .. " bytes", s.size ~= D.size
  end
  return tostring(s.channel), s.channel ~= D.channel
end
P.shown = shown -- for tests/data/espnowlab_app.lua

function P.draw()
  local n = 0
  for keys, label, name, note in ITEMS:gmatch(ITEM) do
    n = n + 1
    local y, here = 3 + n * 10, n == cursor
    local value, changed, own = shown(name)
    if here then box(0, y - 1, 240, 9, C.dim) end
    text(2, y, #keys == 2 and keys:sub(1, 1) .. "/" .. keys:sub(2) or keys, C.yellow)
    text(26, y, label, here and C.white or C.lgrey)
    text(80, y, value, changed and C.orange or C.white)
    text(142, y, own or note, here and C.lgrey or C.grey)
  end
  rule(105)
  local p = peer()
  if linked(p) then
    text(text(2, 110, "HEARS YOU ", C.lgrey), 110, p.theirs .. " dBm", colorOf(p.theirs))
    text(text(118, 110, "YOU HEAR IT ", C.lgrey), 110, p.rssi .. " dBm", colorOf(p.rssi))
  else
    text(2, 108, p and "No answer any more. Still looking..." or "Looking for the yellow display...", C.orange)
    text(2, 117, p and "Go closer, or look at its screen." or "Is its program on it? Press ? for help.", C.lgrey)
  end
end

function P.key(_, _, arrow) return pick(arrow) end

return P
