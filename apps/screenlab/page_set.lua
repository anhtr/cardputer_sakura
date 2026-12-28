-- SET: every setting on a row. (The keys themselves are in main.lua.)

local P = { title = "SET", foot = "\24\25 pick|\27\26 set|ENT log", every = 200 }

local shown = require("rows")
package.loaded.rows = nil
local VISIBLE = 10

function P.draw()
  local first, n = math.max(1, math.min(cursor - VISIBLE // 2, N_ITEMS - VISIBLE + 1)), 0
  for keys, label, name, note in ITEMS:gmatch(ITEM) do
    n = n + 1
    if n >= first and n < first + VISIBLE then
      local y, here = 12 + (n - first) * 10, n == cursor
      local value, changed, own = shown(name)
      if here then screen.rect(0, y - 1, 240, 9, C.dim, true) end
      text(2, y, #keys == 2 and keys:sub(1, 1) .. "/" .. keys:sub(2) or keys, C.yellow)
      text(26, y, label, here and C.white or C.lgrey)
      text(84, y, value, changed and C.orange or C.white)
      text(146, y, own or note, here and C.lgrey or C.grey)
    end
  end
  local h = 100 * VISIBLE // N_ITEMS
  screen.rect(238, 11 + (100 - h) * (first - 1) // (N_ITEMS - VISIBLE), 2, h, C.grey, true)
  rule(111)
  -- What the hardware says: the light now, whether the panel did what it was told.
  local light = "-"
  if info then
    light = info.mode == "high" and "100%" or info.mode == "low" and "off" or info.duty * 100 // (1 << info.bits) .. "%"
  end
  local x = pair(2, 114, "LIGHT", light, C.cyan)
  local fits = panelFits()
  x = pair(x, 114, "PANEL", fits and "ok" or fits == nil and "-" or "differs", fits and C.green or C.orange)
  local d = drain()
  if d then d = string.format("%.1fmV/m", d) end
  if x + 36 + (d and #d or 1) * 6 <= 240 then pair(x, 114, "DRAIN", d or "-") end
end

function P.key(k, _, arrow) return pick(arrow, k.shift) end

return P
