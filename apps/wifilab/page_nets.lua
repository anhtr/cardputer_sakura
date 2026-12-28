-- NETWORKS: every network of the last scan, and how full each channel is.

local P = { title = "NETWORKS", foot = "s scan|\24\25 pick" }

local VISIBLE = 9
local COLORS = { C.green, C.yellow, C.pink, C.cyan, C.orange, C.blue, C.red, C.lgrey }

-- How much the other networks fill a channel: a network reaches 4 channels to each side,
-- less and less, and a loud one counts more.
local function fill(ch)
  local sum = 0
  for _, n in ipairs(nets) do
    local away = math.abs(n.channel - ch)
    if away < 5 and n.ssid ~= info.ssid then sum = sum + math.max(1, n.rssi + 95) * (5 - away) / 5 end
  end
  return sum
end

function P.enter() if not nets and not scanning and info.connected then scan() end end

function P.draw()
  if not nets or #nets == 0 then
    text(2, 14, scanning and "Looking on every channel..." or nets and "No networks found." or "Press s to look for networks.", C.lgrey)
    return
  end
  netAt = math.min(netAt, #nets)
  local first = math.max(1, math.min(netAt - VISIBLE // 2, #nets - VISIBLE + 1))
  for k = first, math.min(#nets, first + VISIBLE - 1) do
    local n, y, color = nets[k], 12 + (k - first) * 9, COLORS[(k - 1) % #COLORS + 1]
    if k == netAt then box(0, y - 1, 237, 9, C.dim) end
    box(2, y + 1, 5, 5, color)
    local name = (n.ssid ~= "" and n.ssid or "(no name)"):gsub("[^\32-\126]", "?"):sub(1, 16)
    text(11, y, name, info.ssid == n.ssid and C.green or C.white)
    text(112, y, n.rssi .. " dBm", C.cyan)
    text(166, y, "ch" .. n.channel, C.lgrey)
    box(196, y + 1, math.max(1, math.min(40, (n.rssi + 95) * 40 // 60)), 5, color)
  end
  if #nets > VISIBLE then
    local h = 81 * VISIBLE // #nets
    box(238, 11 + (81 - h) * (first - 1) // (#nets - VISIBLE), 2, h, C.grey)
  end
  rule(94)
  local best, top, levels = 1, 60, {}
  for ch = 1, 11 do
    levels[ch] = fill(ch)
    top = math.max(top, levels[ch])
    if ch % 5 == 1 and levels[ch] < levels[best] then best = ch end
  end
  text(2, 97, "HOW FULL", C.lgrey)
  text(2, 106, scanning and "looking" or "CHANNEL", C.lgrey)
  text(2, 116, "BEST: " .. best, C.green)
  local mine = nets[netAt].channel
  for ch = 1, 11 do
    local x, h = 58 + (ch - 1) * 16, 1 + math.floor(levels[ch] * 15 / top)
    box(x, 112 - h, 13, h, h > 10 and C.red or h > 5 and C.yellow or C.green)
    if math.abs(ch - mine) <= 2 then box(x - 1, 113, 16, 1, C.white) end -- what the picked one takes
    text(x + (ch > 9 and 1 or 4), 116, tostring(ch), ch == best and C.green or ch % 5 == 1 and C.white or C.grey)
  end
end

function P.key(_, _, arrow)
  if (arrow == "up" or arrow == "down") and nets and #nets > 0 then
    netAt = (netAt - 1 + (arrow == "down" and 1 or -1)) % #nets + 1
    beep(700, 15)
    return true
  end
end

return P
