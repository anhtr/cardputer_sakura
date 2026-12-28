-- SET: every setting and test on a row. (The keys themselves are in main.lua.)

local P = { title = "SET", foot = "\24\25 pick|\27\26 set|ENT log" }

local VISIBLE = 10

-- A row's value, whether it is not the firmware's, and a note where the one in ITEMS isn't enough.
local function shown(name)
  local i = info
  if name == "radio" then
    return onOff(i.on), not i.on, not i.on and "no Wi-Fi at all" or not i.connected and "joining..."
      or string.format(i.rssi > -100 and "%ddBm ch%d %s%d" or "%d ch%d %s%d", i.rssi, i.channel, i.phy, i.link_bw)
  elseif name == "limit" then return onOff(not s.limit), s.limit, s.limit and "listen to 100" or nil
  elseif name == "beeps" then return onOff(beeps), not beeps
  elseif name == "load" then
    return s.load and "download" or "idle", s.load, s.load and loadN > 0
      and (loadN < 1000 and loadN .. "x " or "") .. string.format("%.0f KB/s", kbps(loadBytes, loadMs)) or nil
  elseif name == "scan" then
    return scanning and "looking" or nets and #nets .. " found" or "-", false,
      nets and nets[1] and string.format("best %d dBm", nets[1].rssi)
  elseif name == "ping" then
    if burst then return "...", false, #burst .. " of " .. PINGS end
    if not ping then return "-" end
    return ping.avg and string.format(ping.avg < 100 and "%.1f ms" or "%.0f ms", ping.avg) or "-", ping.lost > 0, ping.loss .. "% lost"
  elseif name == "speed" then
    return speed and string.format("%.0f KB/s", speed.kbps) or "-", false, speed and "after " .. speed.head_ms .. " ms"
  elseif not i.on then return "-"
  elseif name == "tx" then return string.format("%g dBm", TXS[s.tx]), s.tx ~= D.tx
  elseif name == "ps" then return PSS[s.ps], s.ps ~= D.ps, s.ps == 1 and "never sleeps" or s.ps == 3 and "sleeps longer" or nil
  elseif name == "listen" then return "1 in " .. LISTENS[s.listen], s.listen ~= D.listen, s.ps == 3 and "used now" or nil
  elseif name == "proto" then return PROTOS[s.proto], s.proto ~= D.proto
  end
  return BWS[s.bw] .. " MHz", s.bw ~= D.bw
end
P.shown = shown -- for tests/data/wifilab_app.lua

function P.draw()
  local first, n = math.max(1, math.min(cursor - VISIBLE // 2, N_ITEMS - VISIBLE + 1)), 0
  for keys, label, name, note in ITEMS:gmatch(ITEM) do
    n = n + 1
    if n >= first and n < first + VISIBLE then
      local y, here = 12 + (n - first) * 10, n == cursor
      local value, changed, own = shown(name)
      if here then box(0, y - 1, 237, 9, C.dim) end
      text(2, y, #keys == 2 and keys:sub(1, 1) .. "/" .. keys:sub(2) or keys, C.yellow)
      text(26, y, label, here and C.white or C.lgrey)
      text(84, y, value, changed and C.orange or C.white)
      text(146, y, own or note, here and C.lgrey or C.grey)
    end
  end
  local h = 100 * VISIBLE // N_ITEMS
  box(238, 11 + (100 - h) * (first - 1) // (N_ITEMS - VISIBLE), 2, h, C.grey)
  rule(111)
  local dr, sec = drain(), sinceS()
  local x = pair(2, 114, "DRAIN", dr and string.format("%.2fmV/m", dr) or "wait 1 min", C.cyan)
  x = text(x - 2, 114, string.format("%d:%02d", sec // 60, sec % 60), C.grey) + 8
  local drops = info.drops or 0
  x = pair(x, 114, "DROPS", tostring(drops), drops > 0 and C.orange)
  local t = temp and string.format("%.0f\248C", temp) or ""
  if x + #t * 6 <= 238 then text(238 - #t * 6, 114, t, C.white) end
end

function P.key(_, _, arrow) return pick(arrow) end

return P
