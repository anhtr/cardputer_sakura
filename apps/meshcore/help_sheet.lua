-- The cheat sheet, HELP's first page: every key at a glance. Loaded only to draw it.
local PAGES = "PUBLIC:cyan PEOPLE:green ME:white HELP:orange"
local ROWS = "CHAT:ENT:send,Fn\24\25:scroll,Fn+DEL:clear|PEOPLE:\24\25:pick,ENT:private chat,a:hello|"
  .. "ME:n:name,s:sending,k:sound,a:hello|"
local NOTES = "cyan:PUBLIC:everyone can read it|green:hello:sends your name and key|"
  .. "green:passed on:a repeater sent it further|green:delivered:it is on their device|orange:no receipt:it may not have arrived|"
local x, y = tag(2, 14, "TAB", C.yellow) + 5, 14
for name, color in PAGES:gmatch("(%u+):(%l+)") do x = text(x, y, name, C[color]) + 7 end
rule(25)
y = 30
for name, keys in ROWS:gmatch("(%u+):([^|]+)|") do
  text(2, y, name, C.lgrey)
  x = 44
  for key, what in keys:gmatch("([^:,]+):([^,]+)") do x = text(tag(x, y, key, C.yellow) + 3, y, what, C.white) + 5 end
  y = y + 11
end
text(tag(44, y, "?", C.yellow) + 3, y, "help (chat: on an empty line)", C.white)
rule(74)
y = 78
for color, name, what in NOTES:gmatch("(%l+):([%a ]+):([^|]+)|") do
  text(2, y, name, C[color])
  text(76, y, what, C.lgrey)
  y = y + 9
end
