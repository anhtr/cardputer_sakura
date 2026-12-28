-- READINGS: what the battery, the backlight, the panel and the log say.

local P = { title = "READINGS", foot = "SPC fade|ENT log", every = 250 }

local BACK, PANEL, POWER = C.blue, C.green, C.pink -- the stripes on the left
local refreshAt = 0

function P.draw(now)
  if now >= refreshAt then
    refreshAt = now + 3000
    refresh = lcd.refresh_hz() -- takes 0.1 s, so only now and then
  end
  local y = 12
  local function row(stripe, label, value, note, color)
    screen.rect(0, y - 1, 2, 9, stripe, true)
    text(5, y, label, C.lgrey)
    text(56, y, value or "-", C.white)
    text(152, y, note or "", color or C.grey)
    y = y + 9
  end
  local volts, d = batteryAvg(), drain()
  row(POWER, "BATTERY", volts and string.format("%.0f mV", volts))
  row(POWER, "DRAIN", d and string.format("%.1f mV a min", d), d and "last 10 min" or "after 1 min")
  row(POWER, "CHIP", temp and string.format("%.1f\248C", temp), "the ESP32")
  y = y + 1

  local freq, duty, freqNote, dutyNote
  if info and (info.mode == "high" or info.mode == "low") then
    freq, duty = "steady", info.mode == "high" and "always on" or "off"
  elseif info then
    freq, duty = info.freq .. " Hz", string.format("%d/%d", info.duty, 1 << info.bits)
    dutyNote = string.format("%.1f %%", info.duty * 100 / (1 << info.bits))
    if info.mode == "default" then freqNote = "the firmware's"
    elseif info.freq ~= s.freq then freqNote = "asked " .. s.freq end
  end
  row(BACK, "FREQ", freq, freqNote)
  row(BACK, "DUTY", duty, dutyNote)
  row(BACK, "FADE", info and info.fading and "running" or faded and "down" or "up")
  y = y + 1

  local fits, panel, format = panelFits(), nil, nil
  if fits ~= nil then
    panel = (bit(status, 17) and "awake" or "asleep") .. (bit(status, 10) and " on" or " off")
      .. (bit(status, 18) and " part." or bit(status, 19) and " idle" or "")
    local px = (status >> 20) & 7
    format = (px == 6 and "18 bit" or px == 5 and "16 bit" or "format " .. px) .. " g" .. ((status >> 6) & 7) + 1
      .. (bit(status, 13) and "" or " inv.")
  end
  local note, color = fits and "as set" or fits == nil and "no answer" or "differs", fits and C.green or C.orange
  row(PANEL, "PANEL", panel, note, color)
  row(PANEL, "FORMAT", format, note, color)
  row(PANEL, "REFRESH", refresh and string.format("%.1f Hz", refresh), "measured")
  row(PANEL, "DRAWING", drawMs and string.format("%.1f ms", drawMs), "at " .. fmtMhz(s.spiHz))
  y = y + 1

  local left = math.max(0, logAt - now) // 1000
  row(C.white, "LOG", rows .. (rows == 1 and " row" or " rows"), string.format("next in %d s", left))
  row(C.white, "FILE", "log_b" .. tostring(sys.boot or 0) .. ".csv")
end

return P
