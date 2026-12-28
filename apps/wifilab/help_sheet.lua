-- The cheat sheet, HELP's first page: every key at a glance. Loaded only to draw it.
local PAGES = "SET:white LINK:green"
local KEYS = "o:radio:orange 1q:TX power:blue 2w:save:green 3e:listen:cyan 4r:protocol:white 5t:bandwidth:pink d:load:orange "
  .. "s:scan:pink p:ping:blue g:speed:cyan l:limit:red k:sound:white SPC:ping:blue DEL:reset:red ENT:log:green ?:page help:white "
local x, y, n = tag(2, 14, "TAB", C.yellow) + 5, 14, 0
for name, color in PAGES:gmatch("(%u+):(%l+)") do x = text(x, y, name, C[color]) + 7 end
x = tag(x + 12, 14, "\24\25", C.yellow) + 3
x = tag(text(x, y, "pick", C.white) + 6, 14, "\27\26", C.yellow) + 3
text(x, y, "set or run", C.white)
rule(25)
for key, what, color in KEYS:gmatch("([%w?]+):([%w ]+):(%l+) ") do
  y = 30 + n // 3 * 11
  text(tag(2 + n % 3 * 80, y, key, key == "DEL" and C.red or C.yellow) + 3, y, what, C[color])
  n = n + 1
end
rule(98)
text(text(2, 103, "LOST THE LINK?", C.red) + 6, 103, "DEL joins again.", C.lgrey)
text(2, 114, "Hold 1 q 3 e, and they go on.", C.lgrey)
