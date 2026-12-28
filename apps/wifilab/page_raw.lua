-- RAW: the addresses, what the radio's driver reports, and the memory.

local P = { title = "RAW", foot = "SPC ping|ENT log" }

-- The reason codes met most often (the 802.11 standard; from 200 on Espressif's own).
local REASONS = { [2] = "login expired", [4] = "silent too long", [8] = "we left", [15] = "password?", [200] = "no beacons",
  [201] = "not found", [202] = "login failed", [203] = "join failed", [204] = "password?", [205] = "join failed" }
local SLEEPS = { none = "never", min = "min modem", max = "max modem" }

function P.draw()
  local i, y = info, 13
  local function row(stripe, label, value, note)
    box(0, y - 1, 2, 10, stripe)
    text(5, y, label, C.lgrey)
    text(68, y, value or "-", C.white)
    text(168, y, note or "", C.grey)
    y = y + 10
  end
  row(C.green, "NETWORK", i.ssid and i.ssid:gsub("[^\32-\126]", "?"):sub(1, 28))
  row(C.green, "MY ADDRESS", i.ip)
  row(C.green, "ROUTER", i.gateway)
  row(C.green, "AGREED ON", i.phy and i.phy .. ", " .. i.link_bw .. " MHz", i.channel and "channel " .. i.channel)
  y = y + 2
  row(C.blue, "ASKED FOR", i.on and i.protocol .. ", " .. i.bandwidth .. " MHz")
  row(C.blue, "TX SET", i.tx_dbm and string.format("%.0f x 0.25", i.tx_dbm * 4), i.tx_dbm and string.format("%.4g dBm", i.tx_dbm))
  row(C.blue, "SLEEP", i.on and (SLEEPS[i.power_save] or "?"))
  row(C.blue, "LISTEN", i.listen_interval and i.listen_interval .. " beacons", i.listen_interval and "every " .. i.listen_interval * 1024 // 10 .. " ms")
  y = y + 2
  local reason = i.last_reason or 0
  row(C.pink, "LAST CODE", reason > 0 and tostring(reason), REASONS[reason])
  local free, piece = sys.heap()
  row(C.pink, "MEMORY", free // 1024 .. " KB free", "piece " .. piece // 1024 .. " KB")
end

return P
