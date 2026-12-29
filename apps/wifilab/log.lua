-- One row in log_b<boot>.csv. main.lua loads this only when there is a row to write.

local NAME = "log_b" .. tostring(sys.boot or 0) .. ".csv"
local HEAD = "boot,uptime_ms,utc,why,bat_mv,drain_mv_min,since_s,temp_c,radio,connected,rssi,channel,phy,link_bw,tx_set_dbm,"
  .. "tx_dbm,power_save,listen,protocol,bandwidth,load,load_count,load_kbps,ping_first_ms,ping_avg_ms,ping_min_ms,"
  .. "ping_max_ms,ping_jitter_ms,ping_loss_pct,dns_ms,tcp_ms,speed_kbps,speed_head_ms,nets,best_rssi,drops,joins,"
  .. "last_reason,rejoin_ms,rssi_min,rssi_avg,rssi_max,link_up_pct,heap_free,keys,limit,test,drop_mv,drop_err_mv,"
  .. "run,try,tries\n"

-- run, try, tries: which run of POWER, which try of the test, or how many an average is of.
return function(why, test, drop, err, run, try, tries)
  if not storage.exists(NAME) and not storage.write(NAME, HEAD) then return false end
  local i, p = info or wifi.info(), ping or {}
  local function b(v) return v and 1 or 0 end
  local function f(v, form) return v and string.format(form or "%.1f", v) or "" end
  local heap = sys.heap()
  local fields = { sys.boot or 0, sys.millis(), sys.utc and sys.utc() or "", why, f(batteryAvg(), "%.0f"), f(drain(), "%.2f"),
    sinceS(), f(temp), b(i.on), b(i.connected), i.rssi or "", i.channel or "", i.phy or "", i.link_bw or "",
    i.on and TXS[s.tx] or "", i.tx_dbm or "", i.power_save or "", i.listen_interval or "", i.protocol or "", i.bandwidth or "",
    s.load and "dl" or "idle", loadN, loadN > 0 and f(kbps(loadBytes, loadMs)) or "", f(p.first, "%.2f"), f(p.avg, "%.2f"),
    f(p.min, "%.2f"), f(p.max, "%.2f"), f(p.jitter, "%.2f"), p.loss or "", f(dnsMs), f(tcpMs), speed and f(speed.kbps) or "",
    speed and speed.head_ms or "", nets and #nets or "", nets and nets[1] and nets[1].rssi or "", i.drops or "", i.joins or "",
    i.last_reason or "", i.rejoin_ms or "", win.lo or "", win.up > 0 and f(win.sum / win.up) or "", win.hi or "",
    win.on > 0 and win.up * 100 // win.on or "", heap or "", keyCount, b(s.limit), -- limit 1: it is lifted
    test or "", f(drop, "%.2f"), f(err, "%.2f"), run or "", try or "", tries or "" }
  for k, v in ipairs(fields) do fields[k] = tostring(v) end
  return storage.append(NAME, table.concat(fields, ",") .. "\n")
end
