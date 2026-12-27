-- The cheat sheet, HELP's first page: every key at a glance. Loaded only to draw it.

local PAGES = "SET:white LEVEL:cyan WAVE:green SPECTRUM:blue WATERFALL:orange GAIN:pink RAW:white REC:red"
-- Keys sit in yellow boxes, as in the footer, and no two neighbors share a color.
local KEYS = "1q:mic gain:white 2w:scale:cyan 3e:volume:green 4r:rate:cyan h:low cut:green a:auto gain:white "
  .. "g:noise gate:green l:low power:white f:weighting:cyan cv:match:white SPC:mic off:orange ENT:log:green "
  .. "z:start over:cyan DEL:reset:red ?:page help:white "
local NOTES = "cyan:dBFS:0 is where the chip clips|pink:GAIN:Space, then quiet for 12 s|red:REC:the only page that saves sound|"

local x, y, n = tag(2, 14, "TAB", C.yellow) + 5, 14, 0
for name, color in PAGES:gmatch("(%u+):(%l+)") do
  if name == "WATERFALL" then x, y = 26, 24 end
  x = text(x, y, name, C[color]) + 8
end
rule(35)
for key, what, color in KEYS:gmatch("([%w?]+):([%l ]+):(%l+) ") do
  y = 39 + n // 3 * 11
  text(tag(2 + n % 3 * 80, y, key, color == "red" and C.red or C.yellow) + 3, y, what, C[color == "red" and "white" or color])
  n = n + 1
end
rule(93)
y = 96
for color, name, what in NOTES:gmatch("(%l+):(%w+):([^|]+)|") do
  text(2, y, name, C[color])
  text(32, y, what, C.lgrey)
  y = y + 9
end
