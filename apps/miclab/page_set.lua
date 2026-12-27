-- SET: every setting on a row. (The keys themselves are in main.lua.)

local P = { title = "SET", foot = "\24\25 pick|\27\26 set|ENT log", every = 250 }

-- What a row shows, and whether that is not the default.
local function shown(name)
  local v = s[name]
  if name == "weight" then return weight and "A" or "flat", not weight
  elseif name == "cal" then return string.format("%+d dB", cal), cal ~= 0
  elseif name == "beeps" then return onOff(beeps), beeps end
  local t
  if type(v) == "boolean" then t = onOff(v)
  elseif name == "rate" then t = v .. " Hz"
  elseif name == "volume" then t = string.format("%+.1f dB", v)
  elseif name == "auto_max" or name == "auto_min" then t = string.format("%.1f dB", AUTO_DB[v + 1])
  elseif name == "auto_step" then t = tostring(2 << v)
  elseif name == "gate" then t = v < 0 and "off" or GATE_DB[v + 1] .. " dB"
  elseif name == "gate_wait" then t = (v + 1) * 2048 * 1000 // s.rate .. " ms"
  elseif name:sub(1, 3) == "cut" then t = tostring(v)
  else t = v .. " dB" end
  return t, v ~= D[name]
end

local VISIBLE = 10

function P.draw()
  local first, n = math.max(1, math.min(cursor - VISIBLE // 2, N_ITEMS - VISIBLE + 1)), 0
  for keys, label, name, _, _, _, note in ITEMS:gmatch(ITEM) do
    n = n + 1
    if n >= first and n < first + VISIBLE then
      local y, here = 12 + (n - first) * 10, n == cursor
      local value, changed = shown(name)
      if here then screen.rect(0, y - 1, 240, 9, C.dim, true) end
      text(2, y, #keys == 2 and keys:sub(1, 1) .. "/" .. keys:sub(2) or keys, C.yellow)
      text(26, y, label, here and C.white or C.lgrey)
      text(92, y, value, changed and C.orange or C.white)
      if name == "rate" then note = string.format("hears to %.3gk", s.rate / 2000) end
      text(146, y, note, here and C.lgrey or C.grey)
    end
  end
  local h = 100 * VISIBLE // N_ITEMS
  screen.rect(238, 11 + (100 - h) * (first - 1) // (N_ITEMS - VISIBLE), 2, h, C.grey, true)
  rule(111)
  local x = pair(2, 114, "LOUD", lv and lv.loud and string.format("%.0fdB", lv.loud) or "-", C.cyan)
  x = pair(x, 114, "PEAK", lv and string.format("%.0fdBFS", lv.peak) or "-")
  pair(x, 114, "CLIPPED", tostring(clipped), clipped > 0 and C.red or C.white)
end

function P.key(_, _, arrow)
  if arrow == "up" or arrow == "down" then
    cursor = (cursor - 1 + (arrow == "up" and -1 or 1)) % N_ITEMS + 1
  elseif arrow then
    change(cursor, arrow == "right" and 1 or -1)
  end
  return arrow
end

return P
