-- LINK: both directions of the connection, and the last tests in full.

local P = { title = "LINK", foot = "SPC ping|g speed" }

local NOW, TEST, FAST = C.green, C.blue, C.pink -- the stripes on the left

local function ms(v) return v and string.format("%.1f", v) or "-" end

function P.draw()
  local y = 13
  local function row(stripe, label, value, note, color)
    box(0, y - 1, 2, 10, stripe)
    text(5, y, label, C.lgrey)
    text(68, y, value, color or C.white)
    text(158, y, note or "", C.grey)
    y = y + 10
  end
  local p = peer()
  local ok = linked(p)
  row(NOW, "DEVICE", p and p.name or "-", ok and "on channel " .. s.channel or p and "out of reach" or "looking...")
  for k = 1, 2 do -- the two ways, each with a bar
    local dbm, noise = ok and (k == 1 and p.theirs or k == 2 and p.rssi), ok and (k == 1 and p.theirNoise or k == 2 and p.noise)
    if dbm then
      box(112, y + 1, math.max(2, math.min(42, (dbm + 95) * 42 // 65)), 5, colorOf(dbm))
    end
    row(NOW, k == 1 and "HEARS YOU" or "YOU HEAR", dbm and dbm .. " dBm" or "-", dbm and dbm - noise .. " over noise", dbm and colorOf(dbm))
  end
  y = y + 2
  local r = ping or {}
  row(TEST, "PING", r.avg and ms(r.avg) .. " ms" or progress() or "Space starts", r.jitter and "jitter " .. ms(r.jitter))
  row(TEST, "FROM TO", r.min and ms(r.min) .. " to " .. ms(r.max) or "-")
  row(TEST, "LOST", r.lost and r.lost .. " of " .. r.count or "-", nil, (r.lost or 0) > 0 and C.orange)
  y = y + 2
  local f = speed or {}
  row(FAST, "SPEED", f.kbps and string.format("%.0f KB/s", f.kbps) or "g starts", f.kbps and string.format("%.2f Mbit/s", f.kbps * 1024 * 8 / 1e6))
  row(FAST, "MESSAGES", f.sent and f.sent .. " in 1 s" or "-", f.sent and SIZES[s.size] .. " bytes")
  row(FAST, "LOST", f.lost and f.lost .. " of " .. f.sent or "-", f.lost and f.loss .. " %", (f.lost or 0) > 0 and C.orange)
  text(5, y + 2, "at " .. RATES[s.rate]:gsub("n", "") .. " Mbit/s, " .. string.format("%g", TXS[s.tx]) .. " dBm"
    .. (s.acks and "" or ", sent once"), C.grey)
end

return P
