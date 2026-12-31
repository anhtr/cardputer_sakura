-- One row in log_b<boot>.csv. main.lua loads this only when there is a row to write.
-- Numbers only: no addresses and no texts, because these files are synced.

local NAME = "log_b" .. tostring(sys.boot or 0) .. ".csv"
local HEAD = "boot,uptime_ms,utc,why,bat_mv,channel,tx_set_dbm,rate_mbit,size,acks,devices,linked,rssi,noise,their_rssi,"
  .. "their_noise,rssi_min,rssi_avg,rssi_max,ping_avg_ms,ping_min_ms,ping_max_ms,ping_jitter_ms,ping_lost,ping_count,"
  .. "speed_kbps,speed_sent,speed_lost,sent,failed,received,dropped,heap_free,keys\n"

-- step: SWEEP's result for one speed, in place of the last ping and speed test.
return function(why, step)
  if not storage.exists(NAME) and not storage.write(NAME, HEAD) then return false end
  local p, st = peer() or {}, espnow.status()
  local r, v = ping or {}, speed or {}
  if step then
    r, v = { avg = step[2], lost = step[1], count = 100 }, step[3] and { kbps = step[3], sent = 100, lost = step[4] } or {}
  end
  local function f(x, form) return x and string.format(form or "%.1f", x) or "" end
  local fields = { sys.boot or 0, sys.millis(), sys.utc and sys.utc() or "", why, f(batteryAvg(), "%.0f"), s.channel, TXS[s.tx],
    (RATES[s.rate]:gsub("n", "")), SIZES[s.size], s.acks and 1 or 0, #peers, linked(peer()) and 1 or 0, p.rssi or "", p.noise or "",
    p.theirs or "", p.theirNoise or "", win.lo or "", win.n > 0 and f(win.sum / win.n) or "", win.hi or "", f(r.avg, "%.2f"),
    f(r.min, "%.2f"), f(r.max, "%.2f"), f(r.jitter, "%.2f"), r.lost or "", r.count or "", f(v.kbps), v.sent or "", v.lost or "",
    st.sent or "", st.failed or "", st.received or "", st.dropped or "", (sys.heap()), keyCount }
  for k, x in ipairs(fields) do fields[k] = tostring(x) end
  win = { n = 0, sum = 0 } -- the next row's window starts
  return storage.append(NAME, table.concat(fields, ",") .. "\n")
end
