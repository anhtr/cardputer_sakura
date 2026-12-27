-- WAVE: the newest samples, drawn so that they stand still.

local P = { title = "WAVE", foot = "\27\26 time|SPC hold" }

local every = 1 -- samples per dot

function P.draw()
  local top, half = 12, 44
  local mid = top + half
  for k = 1, 9 do screen.line(k * 24, top, k * 24, top + 2 * half, C.navy) end
  for k = 0, 4 do screen.line(0, top + k * 22, 239, top + k * 22, k == 2 and C.dim or C.navy) end
  local w = mic.wave(240, every, true)
  if not w or not lv then nothing(46); return end
  local pk = 1
  for k = 1, #w, 2 do pk = math.max(pk, math.abs((string.unpack("<i2", w, k)))) end
  local full = 16
  while full < pk do full = full * 2 end
  local last
  for x = 0, 239 do
    local y = mid - math.floor(string.unpack("<i2", w, 2 * x + 1) * half / full + 0.5)
    if last then screen.line(x - 1, last, x, y, C.green) end
    last = y
  end
  text(2, top + 2, "+" .. full, C.grey)
  text(2, top + 79, "-" .. full, C.grey)
  local t = string.format("%.3g ms/div", 24000 * every / s.rate)
  text(238 - #t * 6, top + 79, t, C.grey)
  local x = pair(2, 104, "LOW", tostring(lv.lo))
  x = pair(x, 104, "HIGH", tostring(lv.hi))
  pair(x, 104, "OFFSET", string.format("%+.0f", lv.offset))
  local hz = mic.tone()
  x = pair(2, 114, "TONE", hz and string.format("%.0f Hz", hz) or "-", C.yellow)
  x = pair(x, 114, "NOTE", hz and note(hz) or "-")
  pair(x, 114, "CLIP", tostring(clipped), clipped > 0 and C.red or C.white)
end

function P.key(_, _, arrow)
  if arrow then every = math.max(1, math.min(4, every + ((arrow == "right" or arrow == "up") and 1 or -1))) end
  return arrow
end

return P
