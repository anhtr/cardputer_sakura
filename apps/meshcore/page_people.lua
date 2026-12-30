-- PEOPLE: who was heard, those with something to read first. Enter opens a private chat.

local P = { title = "PEOPLE", foot = "\24\25 pick|ENT write|a hello|TAB page|? help" }
local ROWS = 10
local KINDS = { [mesh.REPEATER] = "repeater", [mesh.ROOM] = "room", [mesh.SENSOR] = "sensor" }
local list = {}

local function sort()
  list = {}
  for k, p in ipairs(mesh.people) do list[k] = p end
  table.sort(list, function(a, b)
    if (a.unread > 0) ~= (b.unread > 0) then return a.unread > 0 end
    if (a.type == mesh.CHAT) ~= (b.type == mesh.CHAT) then return a.type == mesh.CHAT end
    if a.seen ~= b.seen then return a.seen > b.seen end
    return a.pub < b.pub
  end)
end

-- The row of the picked person; the first until someone is picked.
local function at()
  for k, p in ipairs(list) do if p == picked then return k end end
  return 1
end

function P.draw()
  sort()
  if #list == 0 then
    text(12, 28, "Nobody heard yet", C.yellow)
    for n, line in ipairs(wrap("People appear here when their device says hello to the mesh. Most do that once in a few hours "
      .. "or days, so leave the app open for a while. Press a to say hello yourself: others need that to write to you.", 36)) do
      text(12, 32 + 10 * n, line, C.lgrey)
    end
    return
  end
  local here = at()
  local first = math.max(1, math.min(here - ROWS // 2, #list - ROWS + 1))
  text(4, 13, "NAME", C.grey)
  text(156, 13, "HOPS", C.grey)
  text(204, 13, "HEARD", C.grey)
  for n = first, math.min(#list, first + ROWS - 1) do
    local p, y = list[n], 23 + (n - first) * 10
    if n == here then screen.rect(0, y - 1, 240, 9, C.dim, true) end
    local x = text(4, y, p.name:sub(1, 20), p.type == mesh.CHAT and colorOf(p.name) or C.lgrey)
    if p.unread > 0 then tag(x + 4, y, tostring(p.unread), C.green) end
    text(156, y, KINDS[p.type] or p.hops == 0 and "direct" or tostring(p.hops), p.type == mesh.CHAT and C.white or C.grey)
    local age = ago(p.seen)
    text(236 - #age * 6, y, age, C.lgrey)
  end
end

function P.key(k, char, arrow)
  if arrow == "up" or arrow == "down" then
    if #list > 0 then picked = list[(at() - 1 + (arrow == "up" and -1 or 1)) % #list + 1] end
  elseif k.enter then
    local p = list[at()]
    if not p then buzz()
    elseif p.type ~= mesh.CHAT then
      say("that is a " .. (KINDS[p.type] or "device") .. ", not a person", C.orange)
      buzz()
    else
      picked = p
      openChat(p)
    end
  elseif char == "a" or char == "A" then sayHello()
  else return false end
  return true
end

return P
