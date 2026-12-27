-- WATERFALL: the last seconds of the spectrum as colors.

local P = { title = "WATERFALL", foot = "\24\25 color|SPC hold" }

local ROWS, COLS = 86, 104
local fall, fAt, fTimes, floorDb = {}, 0, {}, -92

function P.zero() fall, fAt, fTimes = {}, 0, {} end
function P.set(name) if name == "rate" then P.zero() end end -- its scale is another one now

function P.tick(now)
  if st.state ~= "listening" then return end
  local col = mic.spectrum(ROWS)
  if not col then return end
  fAt = fAt % COLS + 1
  fall[fAt], fTimes[fAt] = col, now
end

local RAMP

function P.draw(now)
  if not RAMP then
    RAMP = {}
    local stops = { { 0, 0, 0 }, { 0, 0, 120 }, { 80, 0, 170 }, { 220, 40, 90 }, { 255, 150, 0 }, { 255, 255, 80 }, { 255, 255, 255 } }
    for k = 0, 15 do
      local i = math.min(5, k * 6 // 15)
      local f, a, b = k * 6 / 15 - i, stops[i + 1], stops[i + 2]
      local function mix(n) return math.floor(a[n] + (b[n] - a[n]) * f) end
      RAMP[k] = screen.rgb(mix(1), mix(2), mix(3))
    end
  end
  local x0, bot, low = 24, 99, 255 + 2 * floorDb
  for c = 1, COLS do
    local col = fall[(fAt + c - 1) % COLS + 1]
    if col then
      -- Runs of one color in one go.
      local x, from, was = x0 + (c - 1) * 2, 1, nil
      for b = 1, ROWS + 1 do
        local v = b <= ROWS and math.max(0, math.min(15, (col:byte(b) - low) // 8)) or -1
        if v ~= was then
          if was and was > 0 then screen.rect(x, bot - b + 1, 2, b - from, RAMP[was], true) end
          from, was = b, v
        end
      end
    end
  end
  if fAt == 0 then nothing(40) end
  for k = 0, 4 do
    local y = bot - k * ROWS // 4
    screen.line(x0 - 3, y, x0 - 1, y, C.grey)
    text(0, math.max(12, y - 4), kiloHz(k * s.rate / 8):sub(1, 4), C.grey)
  end
  local oldest = fTimes[fAt % COLS + 1] or fTimes[1]
  if oldest then text(24, 102, string.format("%.1f s ago", (now - oldest) / 1000), C.grey) end
  text(214, 102, "now", C.grey)
  local x = text(2, 114, tostring(floorDb), C.lgrey) + 4
  for k = 0, 15 do screen.rect(x + k * 5, 113, 5, 8, RAMP[k], true) end
  x = text(x + 84, 114, floorDb + 60 .. " dBFS", C.lgrey)
  local hz = mic.tone()
  pair(x + 8, 114, "TONE", hz and string.format("%.0fHz", hz) or "-", C.yellow)
end

function P.key(_, _, arrow)
  if arrow then floorDb = math.max(-124, math.min(-60, floorDb + ((arrow == "right" or arrow == "up") and 4 or -4))) end
  return arrow
end

return P
