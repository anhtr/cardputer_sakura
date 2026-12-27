-- The cheat sheet, HELP's first page: every key at a glance. Loaded only to draw it.
local PAGES = "SET:white COLOR:cyan PATTERN:green CURVE:orange POWER:pink RAW:blue"
local KEYS = "1q:red:red 2w:green:green 3e:blue:blue 4r:hue:cyan 5t:satur.:white 6y:bright:green 7u:white:white b:balance:cyan "
  .. "g:curve:orange a:pattern:green 8i:round:white 9o:lowest:cyan m:message:white 0p:screen:orange d:resend:green "
  .. "l:limit:red k:sound:white SPC:on/off:cyan DEL:reset:red ENT:log:green ?:page help:white "
local NOTES = "red:LIMIT:bright up close, and 4x the mA|orange:SCREEN:below 255 the LED loses power|blue:RAW:zx cv fh nj set the bit timing|"
local x, y, n = tag(2, 14, "TAB", C.yellow) + 5, 14, 0
for name, color in PAGES:gmatch("(%u+):(%l+)") do x = text(x, y, name, C[color]) + 7 end
rule(25)
for key, what, color in KEYS:gmatch("([%w?]+):([%l ./]+):(%l+) ") do
  y = 30 + n // 3 * 10
  text(tag(2 + n % 3 * 80, y, key, key == "DEL" and C.red or C.yellow) + 3, y, what, C[color])
  n = n + 1
end
rule(99)
y = 101
for color, name, what in NOTES:gmatch("(%l+):(%w+):([^|]+)|") do
  text(2, y, name, C[color])
  text(42, y, what, C.lgrey)
  y = y + 8
end
