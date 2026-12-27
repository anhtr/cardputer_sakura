-- LEVEL: how loud it is, now and over the last minute.

local P = { title = "LEVEL", foot = "z zero|SPC hold|ENT log" }

local WORDS = { { 30, "very quiet" }, { 45, "a quiet room" }, { 58, "a busy room" }, { 70, "talking nearby" },
  { 85, "loud" }, { 999, "very loud" } }

function P.draw()
  if not lv then nothing(50); return end
  local loud = lv.loud
  local big = not loud and "auto" or math.abs(loud) < 99.95 and string.format("%.1f", loud) or string.format("%.0f", loud)
  screen.text(2, 13, big, C.cyan, 4)
  local at = math.max(102, 6 + #big * 24) -- "-19.5" is wider than "35.2"
  text(at, 15, loud and (weight and "dBA" or "dB") or "gain on:", C.white)
  text(at, 25, loud and "about" or "no loudness", C.grey)
  for _, w in ipairs(WORDS) do
    if loud and loud < w[1] then text(at, 35, w[2], C.lgrey); break end
  end
  local avg = vn > 0 and 10 * math.log(vsum / vn, 10)
  for k, r in ipairs { { "MAX", vmax or false }, { "AVG", avg }, { "MIN", vmin or false } } do
    text(192, 3 + k * 10, r[1], C.lgrey)
    text(216, 3 + k * 10, r[2] and string.format("%4.0f", r[2]) or "   -", C.white)
  end
  -- The chip's own scale: 0 dBFS is where it clips.
  local function px(db) return math.floor(2 + math.max(0, math.min(96, db + 96)) * 236 / 96) end
  screen.rect(1, 48, 238, 10, C.dim)
  local x, amber, red = px(lv.rms), px(-20), px(-6)
  screen.rect(2, 49, math.min(x, amber) - 2, 8, C.green, true)
  if x > amber then screen.rect(amber, 49, math.min(x, red) - amber, 8, C.orange, true) end
  if x > red then screen.rect(red, 49, x - red, 8, C.red, true) end
  screen.rect(math.min(236, px(lv.peak)), 49, 2, 8, C.white, true)
  for db = -80, -20, 20 do
    screen.line(px(db), 58, px(db), 60, C.grey)
    text(px(db) - 9, 62, tostring(db), C.grey)
  end
  text(222, 62, "0", C.grey)
  text(2, 62, "dBFS", C.grey)
  local n = pair(2, 73, "PEAK", string.format("%.1f", lv.peak))
  n = pair(n, 73, "ROOM LEFT", string.format("%.0f dB", -lv.peak), lv.peak > -6 and C.orange or C.green)
  pair(n, 73, "CLIPPED", tostring(clipped), clipped > 0 and C.red or C.white)
  -- The last minute.
  rule(83)
  for db = 40, 80, 20 do
    local y = 123 - (db - 30) * 38 // 60
    screen.line(16, y, 239, y, C.navy)
    text(2, y - 3, tostring(db), C.grey)
  end
  local px0, py0
  for k = 1, HIST do
    local v = hist[(hAt + k - 1) % HIST + 1]
    if v then
      local gx = 239 - (HIST - k) * 223 // HIST
      local gy = math.max(85, math.min(123, 123 - (v - 300) * 38 // 600))
      if px0 then screen.line(px0, py0, gx, gy, C.cyan) end
      px0, py0 = gx, gy
    end
  end
end

return P
