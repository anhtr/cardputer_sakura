-- Battery Logger
-- version: 0.2
-- category: hardware
-- network: wifi
-- Records the battery voltage once a minute until the battery runs out, to
-- measure this device's real discharge curve.
--
-- How to use: charge to full, unplug USB, open this app and leave it running
-- until the Cardputer shuts itself off. Each run goes to a new file in this
-- app's data folder, /files_sakura/apps/batlog/ on the SD card, named
-- log_appbattery_<boot>-<run>[-<UTC date>].csv: the boot number only goes up,
-- so no two runs ever get the same name. Since the load is steady, equal
-- time means equal charge used, so the minute column turns into a
-- percentage: percent left = 100 * (1 - minute / last_minute).
--
-- Columns: minute, UTC time (empty until Wi-Fi has set the clock), average
-- mV over that minute (60 readings), lowest and highest single reading in
-- that minute, how many readings were invalid, wireless ("wifi" when
-- connected, else "none"), boot number, firmware and app version.
-- It declares "network: wifi" so Wi-Fi stays on while it logs, as it did
-- before apps declared their network needs: the curve stays comparable with
-- older logs and the UTC column keeps filling.
--
-- Also handy for checking what the reading looks like with the side switch
-- off on USB (battery disconnected): watch "Spread" and "Bad reads".

local SAMPLE_MS = 1000   -- one reading a second
local ROW_MS    = 60000  -- one row a minute
local TREND_N   = 10     -- trend over the last 10 rows

local file
local start_ms, next_sample, next_row
local sum, count, lo, hi, bad = 0, 0, nil, nil, 0
local last_mv, start_mv
local rows = {}          -- recent minute averages, newest last
local written = 0
local failed = false

local function utc()
  return sys.utc and sys.utc() or ""
end

local function pick_file()
  -- e.g. log_appbattery_00042-1-2026-11-29.csv; never a name already there.
  local date = utc():match("^(%d+%-%d+%-%d+)")
  local function name(run)
    return string.format("log_appbattery_%05d-%d%s.csv", sys.boot or 0, run,
                         date and ("-" .. date) or "")
  end
  local run = 1
  while storage.exists(name(run)) do run = run + 1 end
  return name(run)
end

local function clock(ms)
  local m = ms // 60000
  return string.format("%d:%02d", m // 60, m % 60)
end

local function trend()
  -- mV change per 10 minutes, from the oldest to the newest of the recent rows.
  if #rows < 2 then return nil end
  local span = #rows - 1
  return (rows[#rows] - rows[1]) * 10 // span
end

local function draw()
  local W = screen.width()
  screen.clear(screen.BLACK)
  screen.rect(0, 0, W, 14, screen.NAVY, true)
  screen.text(4, 3, "Battery Logger", screen.WHITE, 1)

  if not sys.battery_mv then
    screen.text(4, 24, "This needs a newer firmware.", screen.ORANGE, 1)
    screen.text(4, 36, "Check for updates, then retry.", screen.WHITE, 1)
    return
  end

  local mv = last_mv or 0
  screen.text(4, 20, string.format("%d.%03d V", mv // 1000, mv % 1000), screen.WHITE, 3)

  local elapsed = sys.millis() - start_ms
  local y = 46
  local function row(label, value, color)
    screen.text(4, y, label, screen.GREY, 1)
    screen.text(76, y, value, color or screen.WHITE, 1)
    y = y + 10
  end
  row("Running", clock(elapsed) .. "  (" .. written .. " rows)")
  row("File", file:gsub("^log_appbattery_", ""), failed and screen.RED or nil)
  local t = trend()
  row("Trend", t and string.format("%+d mV / 10 min", t) or "after 2 rows")
  row("Spread", lo and string.format("%d to %d mV this min", lo, hi) or "-")
  row("Bad reads", tostring(bad) .. " this minute", bad > 0 and screen.ORANGE or nil)
  row("Started at", string.format("%d mV", start_mv or 0))
  if start_mv and start_mv < 4100 then
    row("", "not full: partial curve", screen.ORANGE)
  end
  if failed then row("", "SD write failed", screen.RED) end

  screen.text(4, 127, "Leave on until it powers off. Esc stops", screen.DARKGREY, 1)
end

local function write_row()
  if count == 0 and bad == 0 then return end
  local avg = count > 0 and sum // count or 0
  local minute = (sys.millis() - start_ms) // 60000
  local wireless = net.connected() and "wifi" or "none"
  local line = string.format("%d,%s,%d,%d,%d,%d,%s,%d,%s,%s\n", minute, utc(), avg, lo or 0,
                             hi or 0, bad, wireless, sys.boot or 0, sys.version_name or "",
                             sys.app_version or "")
  if storage.append(file, line) then
    written = written + 1
  else
    failed = true
  end
  if count > 0 then
    rows[#rows + 1] = avg
    if #rows > TREND_N then table.remove(rows, 1) end
  end
  sum, count, lo, hi, bad = 0, 0, nil, nil, 0
end

local function sample()
  local mv = sys.battery_mv()
  if mv < 2500 or mv > 5000 then  -- no battery or a bad read
    bad = bad + 1
    return
  end
  sum, count = sum + mv, count + 1
  if not lo or mv < lo then lo = mv end
  if not hi or mv > hi then hi = mv end
  -- On-screen value: a light running average so it does not flicker.
  last_mv = last_mv and (last_mv * 7 + mv) // 8 or mv
  start_mv = start_mv or mv
end

function on_start()
  start_ms = sys.millis()
  next_sample, next_row = start_ms, start_ms + ROW_MS
  if sys.battery_mv then
    file = pick_file()
    local header = "minute,utc,avg_mv,min_mv,max_mv,bad_reads,wireless,boot,fw_version,app_version\n"
    if not storage.write(file, header) then failed = true end
    sample()
  end
  draw()
end

function on_frame(dt)
  if not sys.battery_mv then return end
  local now = sys.millis()
  if now < next_sample then return end
  next_sample = next_sample + SAMPLE_MS
  sample()
  if now >= next_row then
    next_row = next_row + ROW_MS
    write_row()
  end
  draw()
end

function on_exit()
  -- Keep the partial minute too, so stopping early loses nothing.
  if file then write_row() end
end
