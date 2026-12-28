-- HELP: a cheat sheet of the keys (help_sheet.lua), then what every page and item
-- means, for someone new to hardware. The words are in help_<page>.txt, and only
-- the file of the page on screen is loaded. In a file:
--   =LABEL|keys|Title   starts an item (up to 13 characters in the list)
--   text                a paragraph; the text can't hold a "="
--   >text               something to try
--   ~name               one of the drawings below
-- tests/test_wifilab_help.py checks that every text fits the screen.

local P = {}

local TOPICS = { "sheet", "start", "set", "link", "sweep", "power", "nets", "walk", "raw", "keys" }
local NAMES = { "CHEAT SHEET", "START HERE", "SET", "LINK", "SWEEP", "POWER", "NETWORKS", "WALK", "RAW", "KEYS" }
local ARROW = { [";"] = "\24", ["."] = "\25", [","] = "\27", ["/"] = "\26" }
local X, W, ROWS = 84, 26, 11 -- the text: left edge, characters a line; items in the list
local words, count = "", 0

local function load()
  if helpAt == 1 then words, count = "", 1; return end
  local f = io.open(sys.app_dir .. "/help_" .. TOPICS[helpAt] .. ".txt")
  words = f and f:read("a") or "=NO TEXT||Nothing to show\nThis help file is not on the SD card. Pick Re-download apps in the Settings.\n"
  if f then f:close() end
  count = select(2, words:gsub("=[^|\n]*|", ""))
end

-- Text in lines of W characters. Returns the y after it.
local function wrap(y, str, color)
  local line = ""
  for word in str:gmatch("%S+") do
    if #line + #word + 1 > W and line ~= "" then
      text(X, y, line, color)
      y, line = y + 9, word
    else
      line = line == "" and word or line .. " " .. word
    end
  end
  text(X, y, line, color)
  return y + 9
end

local DRAW = {
  bars = function(y) -- the same signal scale as "dBm" on SET
    for n = 0, 11 do
      local h = 24 - n * 2
      box(X + n * 13, y + 26 - h, 11, h, n < 5 and C.green or n < 8 and C.yellow or C.red)
    end
    text(X, y + 30, "-30", C.lgrey)
    text(X + 65, y + 30, "-67", C.lgrey)
    text(X + 134, y + 30, "-90", C.lgrey)
  end,
  naps = function(y) -- awake over time, with a beacon every 15 pixels
    for n = 0, 2 do
      local y0 = y + n * 14
      text(X, y0, n == 0 and "none" or n == 1 and "min" or "max", C.lgrey)
      box(X + 30, y0 + 8, 126, 1, C.dim)
      if n == 0 then box(X + 30, y0, 126, 8, C.yellow)
      else for x = 0, 120, n == 1 and 15 or 45 do box(X + 30 + x, y0, 4, 8, C.yellow) end end
    end
  end,
  lanes = function(y) -- 5 MHz is 10 pixels: channels 1 to 11
    for n, ch in ipairs { 1, 6, 11 } do
      box(X + 8 + (ch - 1) * 10, y + 2, 39, 16, n == 1 and C.green or n == 2 and C.yellow or C.pink)
      text(X + 8 + (ch - 1) * 10 + (ch > 9 and 14 or 17), y + 6, tostring(ch), C.black)
    end
    box(X + 28, y + 24, 79, 12, C.red)
    text(X + 47, y + 26, "40 MHz", C.black)
  end,
}

function P.draw()
  box(0, 0, 240, 10, C.navy)
  text(2, 1, "HELP", C.white)
  text(32, 1, NAMES[helpAt], C.yellow)
  local at = string.format("page %d of %d", helpAt, #TOPICS)
  text(238 - #at * 6, 1, at, C.lgrey)
  footer("\27\26 " .. (helpAt == 1 and "learn more" or "page|\24\25 item") .. "|TAB back|!Fn+Esc leave")
  if helpAt == 1 then
    require("help_sheet")
    package.loaded.help_sheet = nil
    return
  end
  box(79, 11, 1, 113, C.dim)
  local first, n = math.max(1, math.min(helpItem - ROWS // 2, count - ROWS + 1)), 0
  for label, from in words:gmatch("=([^|\n]*)|()") do
    n = n + 1
    local here = n == helpItem
    if n >= first and n < first + ROWS then
      local y = 13 + (n - first) * 10
      if here then box(0, y - 1, 77, 9, C.dim) end
      text(2, y, label, here and C.white or C.lgrey)
    end
    if here then
      local keys, title, body = words:match("([^|\n]*)|([^\n]*)\n([^=]*)", from)
      text(X, 13, title, C.cyan)
      local x = 239
      if keys:find("^%u") then keys = { keys } else keys = { keys:byte(1, -1) } end
      for k = #keys, 1, -1 do
        local c = type(keys[k]) == "number" and string.char(keys[k]) or keys[k]
        c = ARROW[c] or c
        x = x - #c * 6 - 1
        tag(x, 13, c, C.yellow)
        x = x - 2
      end
      local y = 25
      for line in body:gmatch("[^\n]+") do
        local mark = line:sub(1, 1)
        if mark == ">" then
          text(X, y + 3, "TRY", C.green)
          y = wrap(y + 12, line:sub(2), C.green)
        elseif mark == "~" then DRAW[line:sub(2)](84)
        else y = wrap(y, line, C.white) end
      end
    end
  end
  if count > ROWS then
    local h = 111 * ROWS // count
    box(77, 12 + (111 - h) * (first - 1) // (count - ROWS), 2, h, C.grey)
  end
end

function P.key(_, _, arrow)
  if arrow == "left" or arrow == "right" then
    helpAt, helpItem = (helpAt - 1 + (arrow == "right" and 1 or -1)) % #TOPICS + 1, 1
    load()
  elseif arrow then
    helpItem = (helpItem - 1 + (arrow == "down" and 1 or -1)) % count + 1
  end
  return arrow
end

P.enter = load

return P
