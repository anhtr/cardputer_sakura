-- SET: every setting on a row. (The keys themselves are in main.lua.)

local P = { title = "SET", foot = "\24\25 pick|\27\26 set|ENT log", every = 200 }

-- What a row shows, and whether that is not the default.
local function shown(name)
  local v = s[name]
  if name == "hue" then return hsv[1] .. "\248"
  elseif name == "sat" then return hsv[2] .. " %"
  elseif name == "val" then return tostring(hsv[3])
  elseif name == "r" or name == "g" or name == "b" then return tostring(v)
  elseif name == "beeps" then return onOff(beeps), not beeps
  elseif name == "kelvin" then return v == 0 and "off" or v .. " K", v ~= 0
  elseif name == "bal" then return onOff(v), v
  elseif name == "limit" then return onOff(not v), v
  elseif name == "curve" then return v and "eye 2.2" or "straight", v
  elseif name == "pat" then return SHAPES[v], v ~= 1
  elseif name == "round" then
    if s.pat == MORSE then return s.dot .. " ms", s.dot ~= D.dot end
    return string.format("%.1f s", v), v ~= D.round
  elseif name == "low" then return v .. " %", v ~= 0
  elseif name == "msg" then return #v > 8 and v:sub(1, 7) .. "." or v, v ~= D.msg
  elseif name == "scr" then return tostring(v), v ~= D.scr
  elseif name == "resend" then return v .. " /s", v ~= D.resend end
  return v .. " ns", v ~= D[name]
end

local VISIBLE = 10

function P.draw()
  local first, n = math.max(1, math.min(cursor - VISIBLE // 2, N_ITEMS - VISIBLE + 1)), 0
  for keys, label, name, note in ITEMS:gmatch(ITEM) do
    n = n + 1
    if n >= first and n < first + VISIBLE then
      local y, here = 12 + (n - first) * 10, n == cursor
      local value, changed = shown(name)
      if here then screen.rect(0, y - 1, 240, 9, C.dim, true) end
      text(2, y, #keys == 2 and keys:sub(1, 1) .. "/" .. keys:sub(2) or keys, C.yellow)
      text(26, y, label, here and C.white or C.lgrey)
      text(92, y, value, changed and C.orange or C.white)
      if name == "round" and s.pat == MORSE then note = "one dot"
      elseif name == "limit" and s.limit then note = "up to 255"
      elseif name == "resend" and s.scr < 255 then note = "2 while dim" end
      text(146, y, note, here and C.lgrey or C.grey)
    end
  end
  local h = 100 * VISIBLE // N_ITEMS
  screen.rect(238, 11 + (100 - h) * (first - 1) // (N_ITEMS - VISIBLE), 2, h, C.grey, true)
  rule(111)
  local r, g, b = output()
  local x = pair(2, 114, "SENT", r .. "," .. g .. "," .. b, C.cyan)
  x = pair(x, 114, "LED", string.format("%.1fmA", milliamps(r, g, b)))
  local d = drain()
  if d then d = string.format("%.1fmV/m", d) end
  if x + 36 + (d and #d or 1) * 6 <= 240 then pair(x, 114, "DRAIN", d or "-") end
end

function P.key(_, c, arrow)
  if arrow == "up" or arrow == "down" then
    cursor = (cursor - 1 + (arrow == "up" and -1 or 1)) % N_ITEMS + 1
  elseif arrow then
    press(arrow, itemName(cursor), arrow == "right" and 1 or -1)
  end
  return arrow
end

return P
