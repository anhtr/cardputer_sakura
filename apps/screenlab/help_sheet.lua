-- The cheat sheet, HELP's first page: every key at a glance. Loaded only to draw it.
local PAGES = "SET:white READINGS:green TEST:cyan WAVE:orange LED:pink POWER:blue"
local KEYS = "1q:frequency:blue 2w:bits:white 3e:duty:green 4r:floor:cyan 5t:phase:white 6y:fade time:orange a:PWM/on/off:green s:fade:orange "
  .. "7u:SPI clock:pink 8i:refresh:cyan 9o:porch:white d:sleep:green f:display:white g:idle:pink h:invert:orange "
  .. "j:16/18 bit:cyan z:gamma:blue x:partial:white 0p:LED:orange -[:LED color:green m:LED on:pink "
  .. "l:limit:red k:sound:white SPC:fade:orange DEL:reset:red ENT:log:green ?:page help:white "
local x, y, n = tag(2, 14, "TAB", C.yellow) + 5, 14, 0
for name, color in PAGES:gmatch("(%u+):(%l+)") do x = text(x, y, name, C[color]) + 7 end
rule(25)
for key, what, color in KEYS:gmatch("([%w?%-%[]+):([%w ./]+):(%l+) ") do
  y = 28 + n // 3 * 9
  text(tag(2 + n % 3 * 80, y + 1, key, key == "DEL" and C.red or C.yellow) + 3, y + 1, what, C[color])
  n = n + 1
end
rule(112)
text(text(2, 115, "DARK?", C.red) + 6, 115, "DEL helps", C.lgrey)
text(tag(116, 115, "b", C.yellow) + 3, 115, "picture on TEST", C.white)
