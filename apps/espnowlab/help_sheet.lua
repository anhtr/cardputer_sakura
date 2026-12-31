-- The cheat sheet, HELP's first page: every key at a glance. Loaded only to draw it.
local PAGES = "SET:white LINK:green SWEEP:cyan WALK:blue TALK:pink RAW:white"
local KEYS = "1q:TX power:blue 2w:rate:cyan 3e:size:green 4r:channel:pink t:answers:orange n:device:white "
  .. "p:ping:blue g:speed:cyan k:sound:white DEL:reset:red ENT:log:green ?:page help:white "
  .. "SPC:go:blue \24\25:pick:white \27\26:set or run:white "
local x, y, n = tag(2, 14, "TAB", C.yellow) + 4, 14, 0
for name, color in PAGES:gmatch("(%u+):(%l+)") do x = text(x, y, name, C[color]) + 4 end
rule(25)
for key, what, color in KEYS:gmatch("([%w?\24-\27]+):([%w ]+):(%l+) ") do
  y = 30 + n // 3 * 12
  text(tag(2 + n % 3 * 80, y, key, key == "DEL" and C.red or C.yellow) + 3, y, what, C[color])
  n = n + 1
end
rule(92)
text(text(2, 97, "NOBODY THERE?", C.red) + 6, 97, "Put its program on the", C.lgrey)
text(2, 107, "yellow display. Its light turns green.", C.lgrey)
text(2, 117, "On TALK every key is a letter.", C.lgrey)
