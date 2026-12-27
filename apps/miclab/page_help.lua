-- HELP: a summary of the keys.

local P = { every = 1000 }

-- Keys sit in yellow boxes, as in the footer, and no two neighbors share a color.
local HELP_KEYS = "1q:mic gain:white 2w:scale:cyan 3e:volume:green 4r:rate:cyan h:low cut:green a:auto gain:white "
  .. "g:noise gate:green l:low power:white f:weighting:cyan cv:match:white SPC:mic off:orange ENT:log:green "
local HELP_NOTES = "cyan:dBFS:0 is where the chip clips|green:dB:loudness, calculated|pink:GAIN:Space, then quiet for 12 s|"
  .. "red:REC:the only page that saves sound|blue:PORT:the 3.5 mm port is output only|"
local HELP_PAGES = "SET:white LEVEL:cyan WAVE:green SPECTRUM:blue WATERFALL:orange GAIN:pink RAW:white REC:red"

function P.draw()
  local x, y, n = tag(2, 3, "TAB", C.yellow) + 5, 3, 0
  for name, color in HELP_PAGES:gmatch("(%u+):(%l+)") do
    if name == "WATERFALL" then x, y = 26, 13 end
    x = text(x, y, name, C[color]) + 8
  end
  rule(24)
  for key, what, color in HELP_KEYS:gmatch("(%w+):([%l ]+):(%l+) ") do
    y = 28 + n // 3 * 11
    text(tag(2 + n % 3 * 80, y, key, C.yellow) + 3, y, what, C[color])
    n = n + 1
  end
  rule(72)
  y = 76
  for color, name, what in HELP_NOTES:gmatch("(%l+):(%w+):([^|]+)|") do
    text(2, y, name, C[color])
    text(32, y, what, C.lgrey)
    y = y + 10
  end
  text(tag(2, 126, "Fn+Esc", C.red) + 4, 126, "leaves, and the mic goes off", C.white)
end

return P
