-- One row in log_b<boot>.csv. Numbers and settings, never sound. main.lua loads this
-- only when there is a row to write.

local NAME = "log_b" .. tostring(sys.boot or 0) .. ".csv"
local HEAD = "boot,uptime_ms,utc,why,rate_hz,gain_db,scale_db,volume_db,low_cut,cut1,cut2,auto,auto_max,auto_min,auto_step,"
  .. "gate,gate_wait,low_power,match_db,state,loud_db,weighting,rms_dbfs,peak_dbfs,offset,clipped,lost,tone_hz,tone_dbfs,"
  .. "battery_mv\n"

-- True once the row is on the card. `l` is a reading as from mic.level().
return function(why_, l)
  if not storage.exists(NAME) and not storage.write(NAME, HEAD) then
    return false
  end
  local function f(fmt, v) return v and string.format(fmt, v) or "" end
  local function b(v) return v and 1 or 0 end
  local hz, db = mic.tone()
  l = l or {}
  local loud = l.rms and loudness(weight and l.weighted or l.rms)
  local fields = { sys.boot or 0, sys.millis(), sys.utc and sys.utc() or "", why_, s.rate, s.gain, s.scale, f("%.1f", s.volume),
    b(s.low_cut), s.cut1, s.cut2, b(s.auto), AUTO_DB[s.auto_max + 1], AUTO_DB[s.auto_min + 1], 2 << s.auto_step,
    GATE_DB[s.gate + 1] or "off", s.gate_wait, b(s.low_power), cal, st.state, f("%.1f", loud), weight and "A" or "flat",
    f("%.1f", l.rms), f("%.1f", l.peak), f("%.1f", l.offset), clipped, st.lost or 0, f("%.0f", hz), f("%.1f", db),
    sys.battery_mv and sys.battery_mv() or "" }
  for k, v in ipairs(fields) do fields[k] = tostring(v) end
  if not storage.append(NAME, table.concat(fields, ",") .. "\n") then
    return false
  end
  return true
end
