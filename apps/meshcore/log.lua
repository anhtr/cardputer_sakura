-- One row in log_b<boot>.csv, which file sync uploads: how much was heard and sent, never what,
-- from whom or to whom. main.lua loads this only when there is a row to write.

local NAME = "log_b" .. tostring(sys.boot or 0) .. ".csv"
local COUNTS = { "heard", "damaged", "adverts", "public", "private", "receipts", "other", "sent", "failed", "passed_on",
  "delivered", "unanswered" }

return function(why)
  if not storage.exists(NAME) and not storage.write(NAME, "boot,uptime_ms,utc,why,armed,people,"
      .. table.concat(COUNTS, ",") .. ",last_rssi,last_snr,battery_mv,free_heap\n") then return false end
  local row = { sys.boot or 0, sys.millis(), sys.utc() or "", why, mesh.armed and 1 or 0, #mesh.people }
  for _, name in ipairs(COUNTS) do row[#row + 1] = mesh.count[name] end
  row[#row + 1] = signal and ("%.1f"):format(signal.rssi) or ""
  row[#row + 1] = signal and ("%.1f"):format(signal.snr) or ""
  row[#row + 1] = sys.battery_mv()
  row[#row + 1] = (sys.heap())
  for k, v in ipairs(row) do row[k] = tostring(v) end
  return storage.append(NAME, table.concat(row, ",") .. "\n")
end
