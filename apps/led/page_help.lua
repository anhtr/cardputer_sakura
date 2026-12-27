-- HELP: a cheat sheet of the keys (help_sheet.lua), then what every page and item
-- means, for someone new to hardware. The words are in help_<page>.txt, and only
-- the file of the page on screen is loaded. In a file:
--   =LABEL|keys|Title   starts an item (up to 13 characters in the list)
--   text                a paragraph; the text can't hold a "="
--   >text               something to try
--   ~name               one of the drawings below
-- tests/test_led_help.py checks that every text fits the screen.

local P = { every = 60000 } -- a key draws it at once, and nothing else changes

local TOPICS = { "sheet", "start", "set", "color", "pattern", "curve", "power", "raw", "keys" }
local NAMES = { "CHEAT SHEET", "START HERE", "SET", "COLOR", "PATTERN", "CURVE", "POWER", "RAW", "KEYS" }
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
  mix = function(y)
    local x = X + 78
    screen.circle(x - 34, y + 13, 9, C.red, true)
    text(x - 21, y + 10, "+", C.white)
    screen.circle(x - 4, y + 13, 9, C.green, true)
    text(x + 9, y + 10, "=", C.white)
    screen.circle(x + 26, y + 13, 9, C.yellow, true)
    text(X, y + 28, "red and green make yellow", C.lgrey)
  end,
  pwm = function(y)
    for n = 0, 1 do
      local x, w = X + n * 82, n == 0 and 4 or 16
      for k = 0, 2 do
        screen.rect(x + k * 22, y + 3, w, 20, C.yellow, true)
        screen.line(x + k * 22 + w, y + 22, x + k * 22 + 21, y + 22, C.dim)
      end
      text(x + 18, y + 28, n == 0 and "dim" or "bright", C.lgrey)
    end
  end,
  bit = function(y)
    for n = 0, 1 do
      local x, w = X + 8 + n * 82, n == 0 and 13 or 38
      screen.line(x, y + 22, x, y + 4, C.cyan)
      screen.line(x, y + 4, x + w, y + 4, C.cyan)
      screen.line(x + w, y + 4, x + w, y + 22, C.cyan)
      screen.line(x + w, y + 22, x + 51, y + 22, C.cyan)
      text(x + 9, y + 28, n == 0 and "a zero" or "a one", C.lgrey)
    end
  end,
}

function P.draw()
  collectgarbage() -- taking the text apart leaves a lot, and this runs only after a key
  screen.rect(0, 0, 240, 10, C.navy, true)
  text(2, 1, "HELP", C.white)
  text(32, 1, NAMES[helpAt], C.yellow)
  local at = string.format("page %d of %d", helpAt, #TOPICS)
  text(238 - #at * 6, 1, at, C.lgrey)
  P.foot()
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
      if here then screen.rect(0, y - 1, 79, 9, C.dim, true) end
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
    screen.rect(77, 12 + (111 - h) * (first - 1) // (count - ROWS), 2, h, C.grey, true)
  end
end

function P.foot()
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
