-- One row in log_b<boot>.csv (logName). main.lua loads this only when there is a row to write.

local HEAD = "boot,uptime_ms,utc,why,bat_mv,drain_mv_min,temp_c,bl_mode,freq_set,freq_real,bits,duty,duty_real,floor,"
  .. "hpoint,fade_ms,faded,spi_hz,rate_rtna,porch,sleep,display,idle,invert,depth,gamma,partial,lcd_status,refresh_hz,"
  .. "draw_ms,led_level,led_color,led_on,limit,test,drop_mv,drop_err_mv\n"

-- `test`, `drop` and `err`: what the battery test compared, and what it found.
return function(why, test, drop, err)
  -- An older version of the app, run since the same start, may have made a file with
  -- fewer columns. Then the rows go to a file of their own.
  local f_ = sys.data_dir and io.open(sys.data_dir .. "/" .. logName)
  if f_ then
    if (f_:read("l") or "") .. "\n" ~= HEAD then logName = logName:gsub("%.csv$", "_2.csv") end
    f_:close()
  end
  if not storage.exists(logName) and not storage.write(logName, HEAD) then return false end
  refresh, status, info = lcd.refresh_hz(), lcd.status(), backlight.info()
  local function b(v) return v and 1 or 0 end
  local function f(v, form) return v and string.format(form or "%.1f", v) or "" end
  local fields = { sys.boot or 0, sys.millis(), sys.utc and sys.utc() or "", why, f(batteryAvg(), "%.0f"), f(drain(), "%.2f"),
    f(temp), own and s.mode or "default", s.freq, info.freq, s.bits, s.duty, info.duty, s.floor, s.phase, s.fadeMs, b(faded),
    s.spiHz, s.rate, s.porch, b(s.sleep), b(s.disp), b(s.idle), b(s.inv), s.depth, s.gamma, b(s.partial), f(status, "%08X"),
    f(refresh), f(drawMs), s.led, LEDS[s.color][1], b(s.ledOn), b(s.limit),
    test or "", f(drop, "%.2f"), f(err, "%.2f") }
  for k, v in ipairs(fields) do fields[k] = tostring(v) end
  return storage.append(logName, table.concat(fields, ",") .. "\n")
end
