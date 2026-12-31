-- RAW: the last message as it came in, the addresses, and the radio's counters.

local P = { title = "RAW", foot = "SPC ping|ENT log" }

function P.draw()
  local st, y = espnow.status(), 13
  local function row(stripe, label, value, note)
    box(0, y - 1, 2, 10, stripe)
    text(5, y, label, C.lgrey)
    text(68, y, value or "-", C.white)
    text(180, y, note or "", C.grey)
    y = y + 10
  end
  row(C.green, "YOU", st.address, "ESP-NOW " .. (st.version or "?"))
  row(C.green, "DEVICE", peer() and peer().mac, peer() and "max " .. peer().max)
  y = y + 2
  row(C.blue, "SENT", st.sent and st.sent .. "", st.failed and st.failed .. " failed")
  row(C.blue, "RECEIVED", st.received and st.received .. "", st.dropped and st.dropped .. " missed")
  row(C.blue, "OTHERS", others .. "", "not ours")
  local free, piece = sys.heap()
  row(C.blue, "MEMORY", free // 1024 .. " KB free", "piece " .. piece // 1024 .. "K")
  y = y + 2
  local d, i = last and last[1], last and last[2]
  row(C.pink, "LAST ONE", i and #d .. " bytes, " .. (i.rate or "?"):gsub("n", "") .. " Mbit/s", i and (i.to_all and "to all" or "to you"))
  row(C.pink, "FROM", i and i.from, i and i.rssi .. " dBm")
  for k = 1, i and math.min(#d, 24) or 0, 12 do
    local part = d:sub(k, math.min(k + 11, 24))
    text(5, y, part:gsub(".", function(c) return ("%02X "):format(c:byte()) end), C.cyan)
    y = y + 9
  end
end

return P
