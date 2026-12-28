-- LINK: how good the connection is, the last tests, and the networks around.

local P = { title = "LINK", foot = "SPC ping|s scan|ENT log" }

local NOW, TEST, AIR = C.green, C.blue, C.pink -- the stripes on the left

local function ms(v, form) return v and string.format(form or "%.1f", v) or "-" end

function P.draw()
  local y = 12
  local function row(stripe, label, value, note, color)
    box(0, y - 1, 2, 9, stripe)
    text(5, y, label, C.lgrey)
    text(56, y, value, color or C.white)
    text(158, y, note or "", C.grey)
    y = y + 9
  end
  local i = info
  row(NOW, "SIGNAL", not i.on and "radio off" or not i.connected and "joining..."
    or string.format("%d dBm on ch %d", i.rssi, i.channel), i.connected and i.phy .. " " .. i.link_bw .. " MHz" or nil)
  row(NOW, "RANGE", win.up > 0 and string.format("%d to %d dBm", win.lo, win.hi) or "-", win.up > 0 and "in " .. win.on .. " s" or nil)
  local lost = win.up < win.on
  row(NOW, "UP", win.on > 0 and win.up * 100 // win.on .. " %" or "-", lost and "link was lost" or nil, lost and C.orange)
  local drops, reason, joined = i.drops or 0, i.last_reason or 0, i.rejoin_ms or 0
  row(NOW, "DROPS", drops .. (drops > 0 and reason > 0 and ", reason " .. reason or ""),
    joined > 0 and string.format(joined < 99950 and "joined %.1f s" or "joined %.0f s", joined / 1000) or nil, drops > 0 and C.orange)
  y = y + 1
  local p = ping or {}
  row(TEST, "PING", p.avg and ms(p.avg) .. " ms" or burst and #burst .. " of " .. PINGS or "Space starts",
    p.jitter and "jitter " .. ms(p.jitter) or nil)
  row(TEST, "", ping and ms(p.min) .. " to " .. ms(p.max) or "-", p.first and "first " .. ms(p.first, "%.0f") or nil)
  row(TEST, "LOST", ping and p.lost .. " of " .. PINGS or "-", nil, (p.lost or 0) > 0 and C.orange)
  row(TEST, "GITHUB", tcpMs and ms(tcpMs, "%.0f") .. " ms" or "-", dnsMs and "name " .. ms(dnsMs, "%.0f") or nil)
  rule(y)
  y = y + 3
  if not nets or #nets == 0 then
    row(AIR, "NEARBY", scanning and "looking..." or nets and "no networks" or "s looks for them")
    return
  end
  for k = 1, math.min(#nets, 4) do
    local n = nets[k]
    box(0, y - 1, 2, 9, AIR)
    local name = (n.ssid ~= "" and n.ssid or "(no name)"):gsub("[^\32-\126]", "?"):sub(1, 24)
    text(5, y, name, i.ssid == n.ssid and C.green or C.white)
    text(158, y, n.rssi .. " dBm", C.cyan)
    text(210, y, "ch" .. n.channel, C.lgrey)
    y = y + 9
  end
end

return P
