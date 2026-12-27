-- SPECTRUM: how strong each frequency is, and the strongest since z.

local P = { title = "SPECTRUM", foot = "\27\26 mark|z zero|SPC hold" }

local BANDS = 72
local spec, hold = nil, {}
local mark = 12 -- the marked band, from 0

function P.zero() hold = {} end
P.set = P.zero

function P.read()
  if st.state ~= "listening" then spec = nil; return end
  spec = mic.spectrum(BANDS)
  if not spec then return end
  for b = 1, BANDS do
    local v = spec:byte(b)
    if v > (hold[b] or 0) then hold[b] = v end
  end
end

local function db(byte) return byte / 2 - 127.5 end

function P.draw()
  local top, bot, x0 = 13, 92, 22
  local function y(byte) return bot - math.max(0, byte - 55) * (bot - top) // 200 end -- -100 to 0 dBFS
  for v = -80, -20, 20 do
    screen.line(x0, y(255 + 2 * v), 239, y(255 + 2 * v), C.navy)
    text(0, y(255 + 2 * v) - 3, tostring(-v), C.grey)
  end
  if not spec then nothing(40); return end
  for b = 0, BANDS - 1 do
    local v, x = spec:byte(b + 1), x0 + b * 3
    local here = b == mark
    if here then screen.line(x, top, x, bot, C.dim) end
    screen.rect(x, y(v), 2, bot - y(v), here and C.yellow or C.green, true)
    screen.rect(x, y(hold[b + 1] or 0) - 1, 2, 1, C.red, true)
  end
  screen.line(x0, bot, 239, bot, C.dim)
  for k = 0, 4 do
    local t = kiloHz(k * s.rate / 8)
    text(math.min(240 - #t * 6, x0 + k * 54 - (k > 0 and #t * 3 or 0)), 95, t, C.grey)
  end
  local hz, level = mic.tone()
  local x = pair(2, 105, "LOUDEST", hz and string.format("%.0f Hz", hz) or "-", C.yellow)
  if hz then pair(x, 105, note(hz), string.format("%.0f dB", level)) end
  x = pair(2, 115, "MARK", string.format("%.0f Hz", (mark + 0.5) * s.rate / 2 / BANDS), C.yellow)
  x = pair(x, 115, "NOW", string.format("%.0f", db(spec:byte(mark + 1))))
  pair(x, 115, "MAX", string.format("%.0f dBFS", db(hold[mark + 1] or 0)), C.red)
end

function P.key(_, _, arrow)
  if arrow then mark = (mark + ((arrow == "right" or arrow == "up") and 1 or -1)) % BANDS end
  return arrow
end

return P
