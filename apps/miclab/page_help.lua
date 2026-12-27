-- HELP: a cheat sheet of the keys (help_sheet.lua), then what every page and item
-- means, for someone new to hardware. The words are in help_<page>.txt, and only
-- the file of the page on screen is loaded. In a file:
--   =LABEL|keys|Title   starts an item (up to 13 characters in the list)
--   text                a paragraph; the text can't hold a "="
--   >text               something to try
--   ~name               one of the drawings below
-- tests/test_miclab_help.py checks that every text fits the screen.

local P = { every = 60000 } -- a key draws it at once, and nothing else changes

local TOPICS = { "sheet", "start", "set", "level", "wave", "spec", "fall", "gain", "raw", "rec", "keys" }
local NAMES = { "CHEAT SHEET", "START HERE", "SET", "LEVEL", "WAVE", "SPECTRUM", "WATERFALL", "GAIN", "RAW", "REC", "KEYS" }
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

-- A wave: from y0 down to y0 + 2h, `turns` times over the width, cut off at `most`.
local function wave(x, w, mid, h, turns, most, color)
  local last
  for k = 0, w do
    local v = math.max(-most, math.min(most, h * math.sin(k * turns * 2 * math.pi / w)))
    local y = math.floor(mid - v + 0.5)
    if last then screen.line(x + k - 1, last, x + k, y, color) end
    last = y
  end
end

local DRAW = {
  clip = function(y)
    wave(X, 66, y + 13, 9, 2, 99, C.green)
    wave(X + 82, 66, y + 13, 22, 2, 12, C.red)
    text(X + 21, y + 28, "good", C.green)
    text(X + 88, y + 28, "cut off", C.red)
  end,
  rate = function(y)
    for n = 0, 1 do
      local x, step = X + n * 82, n == 0 and 11 or 3
      wave(x, 66, y + 13, 11, 1, 99, C.dim)
      for k = 0, 66, step do
        screen.rect(x + k - 1, math.floor(y + 12 - 11 * math.sin(k * 2 * math.pi / 66) + 0.5), 2, 2, C.yellow, true)
      end
      text(x + 6, y + 28, n == 0 and "few dots" or "more dots", C.lgrey)
    end
  end,
  freq = function(y)
    wave(X, 66, y + 13, 11, 1.5, 99, C.cyan)
    wave(X + 82, 66, y + 13, 11, 7, 99, C.pink)
    text(X + 24, y + 28, "low", C.cyan)
    text(X + 103, y + 28, "high", C.pink)
  end,
  gain = function(y)
    wave(X, 50, y + 13, 3, 3, 99, C.green)
    text(X + 56, y + 10, "+12dB", C.yellow)
    wave(X + 92, 58, y + 13, 12, 3, 99, C.green)
    text(X + 13, y + 28, "before", C.lgrey)
    text(X + 106, y + 28, "after", C.lgrey)
  end,
  gate = function(y)
    for n = 0, 1 do
      local x = X + n * 82
      for k = 0, 66, 2 do
        local h = (k > 12 and k < 28 or k > 40 and k < 58) and 6 + k * 7 % 6 or n == 0 and 1 + k * 5 % 3 or 0
        screen.line(x + k, y + 13 - h, x + k, y + 13 + h, C.green)
      end
      text(x + 15, y + 28, n == 0 and "gate off" or "gate on", C.lgrey)
    end
  end,
  offset = function(y)
    for n = 0, 1 do
      screen.line(X + n * 82, y + 13, X + n * 82 + 66, y + 13, C.dim)
      wave(X + n * 82, 66, y + (n == 0 and 13 or 7), 7, 2, 99, n == 0 and C.green or C.orange)
    end
    text(X + 15, y + 28, "even", C.green)
    text(X + 85, y + 28, "off center", C.orange)
  end,
  bars = function(y)
    screen.rect(X + 34, y + 6, 84, 9, C.green, true)
    text(X, y + 7, "noise", C.lgrey)
    text(X + 122, y + 7, "cut", C.red)
    text(X + 122, y + 16, "off", C.red)
    text(X + 34, y + 24, "what fits", C.green)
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
