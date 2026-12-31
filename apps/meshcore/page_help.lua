-- HELP: a cheat sheet of the keys (help_sheet.lua), then what every page and item
-- means, for someone new to radio. The words are in help_<page>.txt, and only
-- the file of the page on screen is loaded. In a file:
--   =LABEL|keys|Title   starts an item (up to 13 characters in the list)
--   text                a paragraph; the text can't hold a "="
--   >text               something to try
--   ~name               one of the drawings below
-- tests/test_meshcore_help.py checks that every text fits the screen.

local P = {}

local TOPICS = { "sheet", "start", "public", "people", "me" }
local NAMES = { "CHEAT SHEET", "START HERE", "PUBLIC", "PEOPLE", "ME" }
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
local function flow(y, str, color)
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

local function dot(x, y, name, color)
  screen.circle(x, y, 4, color, true)
  text(x - #name * 3, y + 7, name, C.lgrey)
end

local DRAW = {
  hops = function(y) -- you, two repeaters, a friend
    for n = 0, 2 do screen.line(X + 16 + n * 41, y + 12, X + 41 + n * 41, y + 12, C.dim) end
    dot(X + 10, y + 12, "you", C.green)
    dot(X + 51, y + 12, "relay", C.orange)
    dot(X + 92, y + 12, "relay", C.orange)
    dot(X + 133, y + 12, "Ana", C.cyan)
    text(X + 46, y, "2 hops", C.yellow)
  end,
  reach = function(y) -- how far others reach, and we
    screen.circle(X + 75, y + 20, 19, C.orange)
    screen.circle(X + 75, y + 20, 4, C.green, true)
    text(X + 100, y + 6, "others", C.orange)
    text(X + 100, y + 18, "you", C.green)
  end,
}

function P.draw()
  screen.rect(0, 0, 240, 10, C.navy, true)
  text(2, 1, "HELP", C.white)
  text(32, 1, NAMES[helpAt], C.yellow)
  local at = string.format("page %d of %d", helpAt, #TOPICS)
  text(238 - #at * 6, 1, at, C.lgrey)
  P.keys()
  if helpAt == 1 then
    require("help_sheet")
    package.loaded.help_sheet = nil
    return
  end
  screen.line(79, 11, 79, 123, C.dim)
  local first, n = math.max(1, math.min(helpItem - ROWS // 2, count - ROWS + 1)), 0
  for label, from in words:gmatch("=([^|\n]*)|()") do
    n = n + 1
    local here = n == helpItem
    if n >= first and n < first + ROWS then
      local y = 13 + (n - first) * 10
      if here then screen.rect(0, y - 1, 77, 9, C.dim, true) end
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
          y = flow(y + 12, line:sub(2), C.green)
        elseif mark == "~" then DRAW[line:sub(2)](84)
        else y = flow(y, line, C.white) end
      end
    end
  end
  if count > ROWS then
    local h = 111 * ROWS // count
    screen.rect(77, 12 + (111 - h) * (first - 1) // (count - ROWS), 2, h, C.grey, true)
  end
end

function P.keys()
  screen.rect(0, 125, 240, 10, C.darkred, true)
  local x = text(tag(2, 126, "\27\26", C.yellow) + 3, 126, helpAt == 1 and "learn more" or "page", C.white) + 4
  if helpAt > 1 then x = text(tag(x, 126, "\24\25", C.yellow) + 3, 126, "item", C.white) + 4 end
  x = text(tag(x, 126, "TAB", C.yellow) + 3, 126, "back", C.white) + 4
  text(tag(x, 126, "Fn+Esc", C.red) + 3, 126, "leave", C.white)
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
