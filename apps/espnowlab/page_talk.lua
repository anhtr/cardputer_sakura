-- TALK: type a line, and it shows on the display. Its button answers.

local P = { title = "TALK", foot = "type|ENT send", types = true }

local MOST = 36 -- characters: one line here

function P.draw()
  if #lines == 0 then
    text(2, 20, "Type something and press Enter.", C.white)
    text(2, 32, "It shows on the yellow display.", C.lgrey)
    text(2, 50, "Press BOOT on the back of the display,", C.lgrey)
    text(2, 60, "and it tells you here.", C.lgrey)
  end
  for k, l in ipairs(lines) do
    local y = 3 + k * 11
    local mine = l.who == "me"
    local x = mine and 14 or text(2, y, l.who, C.pink) + 6
    if mine then
      text(2, y, l.state == "ok" and "\251" or l.state and "x" or ".", l.state == "ok" and C.green or l.state and C.red or C.grey)
    end
    text(x, y, l.text, l.state == "lost" and C.orange or C.white)
  end
  rule(112)
  text(2, 115, ">", C.yellow)
  box(text(14, 115, typed, C.white) + 1, 115, 5, 8, #typed < MOST and C.grey or C.red)
end

function P.key(k)
  if k.enter then
    if typed:find("%S") and sendText(typed) then typed = "" end
  elseif k.backspace or k.delete then typed = typed:sub(1, -2)
  elseif k.char or k.space then
    local c = k.char or " "
    if #typed < MOST and c:find("^[ -~]$") then typed = typed .. c else buzz() end
  end
  return true -- every key belongs to the text
end

return P
