-- PUBLIC, and a private chat: the messages, newest at the bottom, and the line being typed.

local P = { typing = true }
local WIDTH = 40
local STATE = { -- how our own message is doing: words, color
  waiting = { "sending", C.lgrey }, sent = { "sent", C.lgrey }, failed = { "not sent", C.red },
  delivered = { "delivered", C.green }, unanswered = { "no receipt", C.orange },
}

function P.enter()
  local who = chat.who
  P.title = "PUBLIC"
  P.foot = "ENT send|Fn\24\25 scroll|TAB page|? help"
  if chat == publicChat then publicChat.unread = 0 else P.title, P.foot = nil, "ENT send|Fn\24\25 scroll|TAB back|? help" end
end

function P.leave() if chat.who then chat.who.draft = chat.draft end end

local function room()
  return chat.who and mesh.MAX_TEXT or mesh.MAX_TEXT - #mesh.name - 2 -- our name goes along
end

local function status(m)
  local s = STATE[m.state] or STATE.sent
  local words, color = s[1], s[2]
  if m.heard > 0 and m.state ~= "delivered" then
    words, color = "passed on x" .. m.heard, C.green
  elseif m.state == "waiting" and m.tries and m.tries > 1 then words = "try " .. m.tries end
  if m.state == "unanswered" then words, color = s[1], s[2] end
  return words, color
end

-- One message with its last line at `y`. Returns the y of the line above it.
local function drawMessage(m, y)
  local name = m.out and "me" or m.name:sub(1, 24)
  local lines = wrap(m.text, WIDTH, WIDTH - #name - 6) -- room for the name and the age
  local words, color
  if m.out then
    words, color = status(m)
    local used = #lines[#lines] + (#lines == 1 and #name + 6 or 0)
    if used + #words + 1 > WIDTH then lines[#lines + 1] = "" end
  end
  local top = y - 9 * (#lines - 1)
  for n, line in ipairs(lines) do
    local x, ly = 0, top + 9 * (n - 1)
    if ly >= 11 then
      if n == 1 then
        x = text(0, ly, name, m.out and C.green or colorOf(m.name)) + 6
        local age = ago(m.at)
        text(240 - #age * 6, ly, age, C.grey)
      end
      x = text(x, ly, line, C.white)
      if n == #lines and words then text(x + (line == "" and 0 or 6), ly, words, color) end
    end
  end
  return top - 11 -- with a little space
end

function P.draw()
  local most = room()
  local typed = wrap(chat.draft .. "_", WIDTH - 2)
  while #typed > 4 do table.remove(typed, 1) end
  local top = 124 - 9 * #typed
  local list = chat.list
  if #list == 0 then
    local hint = chat.who and "Only the two of you can read this. A receipt says that it arrived."
      or "Listening. Everyone nearby with MeshCore can read and write here. New messages appear by themselves."
    for n, line in ipairs(wrap(hint, 36)) do text(12, 30 + 10 * n, line, C.lgrey) end
  end
  local y = top - 11
  for n = #list - chat.back, 1, -1 do
    y = drawMessage(list[n], y)
    if y < 11 then break end
  end
  screen.rect(0, top - 2, 240, 127 - top, C.black, true)
  rule(top - 2)
  if chat.back > 0 then
    local more = " \25 " .. chat.back .. " newer "
    screen.rect(180 - #more * 3, top - 6, #more * 6, 8, C.dim, true)
    text(180 - #more * 3, top - 6, more, C.white)
  end
  text(0, top, ">", C.green)
  for n, line in ipairs(typed) do text(12, top + 9 * (n - 1), line, C.white) end
  local left = most - #chat.draft
  if left < 40 then
    local s = tostring(left)
    text(240 - #s * 6, top - 11, s, left < 10 and C.orange or C.grey)
  end
end

function P.key(k, char, arrow)
  if arrow == "up" or arrow == "down" then
    local back = math.max(0, math.min(#chat.list - 1, chat.back + (arrow == "up" and 1 or -1)))
    if back == chat.back then buzz() end
    chat.back = back
  elseif arrow then return true
  elseif k.enter then sendDraft()
  elseif k.delete then chat.draft = ""
  elseif k.backspace then chat.draft = chat.draft:sub(1, -2)
  elseif char == "?" and chat.draft == "" then return false
  elseif char and char:byte() >= 32 and char:byte() < 127 then
    if #chat.draft < room() then chat.draft = chat.draft .. char else buzz() end
  end
  return true
end

return P
