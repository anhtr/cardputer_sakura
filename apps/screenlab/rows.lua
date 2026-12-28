-- What a row of the SET page shows: its value, whether that is not the default, and a
-- note where the one in ITEMS (main.lua) isn't enough. SET and TEST load this.

-- Pictures a second for each value of the panel's rate setting, 0 to 31, with the
-- usual porch (ST7789 datasheet, FRCTRL2).
local RATE_HZ = { 119, 111, 105, 99, 94, 90, 86, 82, 78, 75, 72, 69, 67, 64, 62, 60, 58, 57, 55, 53, 52, 50, 49, 48, 46, 45,
  44, 43, 42, 41, 40, 39 }

local function hz(f)
  if f < 1000 then return f .. " Hz" end
  if f < 10000 then return string.format("%.2f kHz", f / 1000) end
  if f < 1000000 then return string.format(f < 100000 and "%.1f kHz" or "%.0f kHz", f / 1000) end
  return string.format("%.2f MHz", f / 1000000)
end

local function percent(duty) return string.format("%.1f %%", duty * 100 / full()) end

return function(name)
  local v = s[name]
  if name == "freq" then return hz(v), v ~= D.freq, "up to " .. hz(maxFreq())
  elseif name == "duty" then return s.bits == 14 and tostring(v) or v .. "/" .. full(), v << D.bits ~= D.duty << s.bits, "on " .. percent(v)
  elseif name == "floor" then return tostring(v), v ~= D.floor, "dimmest " .. percent(floorDuty())
  elseif name == "fadeMs" then return v < 1000 and v .. " ms" or string.format("%.1f s", v / 1000), v ~= D.fadeMs
  elseif name == "mode" then return v == "pwm" and "PWM" or "steady " .. (v == "high" and "on" or "off"), v ~= D.mode
  elseif name == "fade" then
    return info and info.fading and "running" or faded and "down" or "up", faded, s.mode ~= "pwm" and "needs PWM (a)" or nil
  elseif name == "spi" then return fmtMhz(s.spiHz), v ~= D.spi, s.spi == 7 and "over its spec" or s.limit and "up to 80" or "up to 40"
  elseif name == "rate" then return RATE_HZ[v + 1] .. " Hz", v ~= D.rate, "panel value " .. v
  elseif name == "depth" then return v .. " bit", v ~= D.depth
  elseif name == "color" then return LEDS[v][1], v ~= D.color
  elseif name == "led" then return tostring(v), v ~= D.led, s.limit and "up to 255" or "up to 64"
  elseif name == "limit" then return onOff(not v), v, v and "80 MHz, LED 255" or "keeps to spec"
  elseif name == "beeps" then return onOff(beeps), not beeps
  elseif type(v) == "boolean" then return onOff(v), v ~= D[name] end
  return tostring(v), v ~= D[name]
end
