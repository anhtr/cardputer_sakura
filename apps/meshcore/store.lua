-- What the app keeps on the SD card, with private.*: a folder that is never synced.
-- main.lua and the pages load this when there is something to read or write.
--   me.txt                  our name, the last time used, sounds
--   people.txt              a line for each person: key, type, times, way, name
--   chat_<public or key>.txt  a line for each message; a line "= time state" says how one went
-- A line's parts are split by tabs, which no message can hold (main.lua's plain()). A chat's
-- file only grows; the app reads its end.

local S = {}
local TAIL = 6000 -- bytes read from the end of a chat, about 30 messages

local function hex(s) return (s:gsub(".", function(c) return ("%02x"):format(c:byte()) end)) end
local function unhex(s) return (s:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end)) end

function S.saveMe(sound)
  return private.write("me.txt", ("%s\n%d\n%d\n"):format(mesh.name, mesh.lastTime(now()), sound and 1 or 0))
end

-- name, last time, sound; or nil the first time
function S.loadMe()
  local name, time, sound = (private.read("me.txt") or ""):match("^([^\n]+)\n(%d+)\n(%d)")
  if name then return name, math.tointeger(tonumber(time)), sound == "1" end
end

-- Written in pieces: all of it as one text would need 40 KB for a moment.
function S.savePeople()
  local t, ok = {}, private.write("people.txt", "")
  for k, p in ipairs(mesh.people) do
    t[#t + 1] = table.concat({ hex(p.pub), p.type, p.ts, p.seen, p.hops, p.plen or "-", hex(p.path or ""),
      p.keep and 1 or 0, p.unread, p.name }, "\t") .. "\n"
    if #t == 5 or k == #mesh.people then ok, t = private.append("people.txt", table.concat(t)) and ok, {} end
  end
  return ok
end

function S.loadPeople()
  for line in (private.read("people.txt") or ""):gmatch("[^\n]+") do
    local f = {}
    for part in line:gmatch("[^\t]+") do f[#f + 1] = part end
    if #f == 9 then table.insert(f, 7, "") end -- a way without stops has no text
    local n = {}
    for k = 2, 9 do n[k] = math.tointeger(tonumber(f[k])) end
    if #f == 10 and #f[1] == 64 and n[2] and n[3] and n[4] and n[5] then
      mesh.people[#mesh.people + 1] = { pub = unhex(f[1]), type = n[2], ts = n[3], seen = n[4], hops = n[5],
        plen = n[6], path = n[6] and unhex(f[7]), keep = n[8] == 1, unread = n[9] or 0, name = f[10] }
    end
  end
end

local function file(p) return "chat_" .. (p and hex(p.pub:sub(1, 8)) or "public") .. ".txt" end

-- `p` is the person, or nil for the Public channel.
function S.add(p, m)
  return private.append(file(p), table.concat({ m.out and ">" or "<", m.ts, now(), m.state or "-", m.name, m.text }, "\t") .. "\n")
end

function S.state(p, m)
  local state = m.state == "sent" and m.heard > 0 and "heard" .. m.heard or m.state
  return private.append(file(p), ("=\t%d\t%s\n"):format(m.ts, state))
end

-- The newest messages of a chat, at most `most`, oldest first.
function S.load(p, most)
  local list = {}
  local f = io.open(sys.private_dir .. "/" .. file(p), "rb")
  if not f then return list end
  local size = f:seek("end")
  f:seek("set", math.max(0, size - TAIL))
  local text = f:read("a")
  f:close()
  if size > TAIL then text = text:match("\n(.*)") or "" end -- it starts in the middle of a line
  for line in text:gmatch("[^\n]+") do
    local mark, ts, a, state, name, words = line:match("^([<>=])\t(-?%d+)\t([^\t]*)\t?([^\t]*)\t?([^\t]*)\t?(.*)$")
    if mark == "=" then
      for k = #list, 1, -1 do
        local m = list[k]
        if m.out and m.ts == math.tointeger(tonumber(ts)) then
          m.state, m.heard = a:match("^%a+"), math.tointeger(tonumber(a:match("%d+"))) or 0
          if m.state == "heard" then m.state = "sent" end
          break
        end
      end
    elseif mark then
      list[#list + 1] = { out = mark == ">", ts = math.tointeger(tonumber(ts)), at = math.tointeger(tonumber(a)) or 0,
        state = state, heard = 0, name = name, text = words }
      if #list > most then table.remove(list, 1) end
    end
  end
  for _, m in ipairs(list) do if m.state == "waiting" then m.state = "sent" end end -- the app was closed meanwhile
  return list
end

return S
