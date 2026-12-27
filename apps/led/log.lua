-- One row in log_b<boot>.csv. main.lua loads this only when there is a row to write.

local NAME = "log_b" .. tostring(sys.boot or 0) .. ".csv"
local HEAD = "boot,uptime_ms,utc,why,red,green,blue,kelvin,balance,curve,pattern,round_ms,lowest,sent_red,sent_green,sent_blue,"
  .. "led_on,calc_ma,limit,backlight,resend_ms,t0h_ns,t0l_ns,t1h_ns,t1l_ns,sends,battery_mv,drain_mv_min,drop_mv,drop_err_mv\n"

return function(why)
  if not storage.exists(NAME) and not storage.write(NAME, HEAD) then return false end
  local function b(v) return v and 1 or 0 end
  local function f(v) return v and string.format("%.2f", v) or "" end
  local r, g, bl = output()
  local t = why == "power_test" and result or {}
  local fields = { sys.boot or 0, sys.millis(), sys.utc and sys.utc() or "", why, s.r, s.g, s.b, s.kelvin, b(s.bal), b(s.curve),
    SHAPES[s.pat], roundMs(), s.low, r, g, bl, b(on), f(t.mA or milliamps(r, g, bl)), b(s.limit), s.scr, sendGap(),
    s.t0h, s.t0l, s.t1h, s.t1l, sends, f(batteryAvg()), f(drain()), f(t.drop), f(t.err) }
  for k, v in ipairs(fields) do fields[k] = tostring(v) end
  return storage.append(NAME, table.concat(fields, ",") .. "\n")
end
