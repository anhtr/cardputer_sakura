-- Notes
-- version: 0.1
-- category: tools
-- Type a line and press Enter to save it. Backspace on an empty line
-- removes the newest note. Notes are kept in notes.txt on the SD card.

local FILE = "notes.txt"
local notes = {}
local input = ""

local function load()
  local text = storage.read(FILE)
  if not text then return end
  for line in text:gmatch("[^\n]+") do
    notes[#notes + 1] = line
  end
end

local function save()
  storage.write(FILE, table.concat(notes, "\n") .. (#notes > 0 and "\n" or ""))
end

local function draw()
  screen.clear(screen.BLACK)
  screen.rect(0, 0, screen.width(), 14, screen.NAVY, true)
  screen.text(4, 3, "Notes (" .. #notes .. ")", screen.WHITE, 1)
  -- Newest notes at the bottom, as many as fit.
  local rows = 10
  local first = math.max(1, #notes - rows + 1)
  local y = 18
  for i = first, #notes do
    local line = notes[i]
    if #line > 39 then line = line:sub(1, 38) .. "~" end
    screen.text(4, y, line, screen.WHITE, 1)
    y = y + 10
  end
  screen.line(0, 120, screen.width() - 1, 120, screen.DARKGREY)
  local shown = input
  if #shown > 37 then shown = shown:sub(-37) end
  screen.text(4, 124, "> " .. shown .. "_", screen.GREEN, 1)
end

function on_start()
  load()
  draw()
end

function on_key(k)
  if k.enter then
    if #input > 0 then
      notes[#notes + 1] = input
      input = ""
      save()
      sound.tone(1000, 20)
    end
  elseif k.backspace or k.delete then
    if #input > 0 then
      input = input:sub(1, -2)
    elseif #notes > 0 then
      table.remove(notes)
      save()
    end
  elseif k.char then
    input = input .. k.char
  end
  draw()
end
