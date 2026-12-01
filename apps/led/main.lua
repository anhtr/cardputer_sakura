-- LED
-- version: 0.2
-- category: hardware
-- Control the RGB LED by hand: color, brightness and a pattern.
-- Up/down (; .) pick a row, left/right (, /) change it (hold to repeat,
-- Shift for steps of 1). Enter cycles the pattern, Space turns the LED off/on.
-- Brightness stops at 128 (about 1/4 of full output) until L turns on the
-- limit breaker, which allows the whole 0..255 range. H shows the help screen.

local ROWS = { "R", "G", "B", "Bright" }
local PATTERNS = { "solid", "blink", "breathe", "rainbow" }
local ROW_COLORS = { screen.RED, screen.GREEN, screen.BLUE, screen.WHITE }
local SAFE_MAX = 128 -- brightness cap while the limit breaker is off

local value = { 255, 80, 160, 64 } -- r, g, b, brightness
local row, pattern, on = 1, 1, true
local unlimited = false              -- limit breaker: brightness may go to 255
local help = false                   -- help screen showing
local t = 0                          -- ms since the pattern started
local held, holdMs = 0, 0            -- arrow held: -1/0/1, and for how long
local sent = {}                      -- last values sent to the LED

local function maxFor(i)
  if i == 4 and not unlimited then return SAFE_MAX end
  return 255
end

-- hue 0..359 at full saturation and value -> r, g, b
local function hue(h)
  local x = (h % 60) * 255 // 60
  local s = h // 60
  if s == 0 then return 255, x, 0
  elseif s == 1 then return 255 - x, 255, 0
  elseif s == 2 then return 0, 255, x
  elseif s == 3 then return 0, 255 - x, 255
  elseif s == 4 then return x, 0, 255
  else return 255, 0, 255 - x end
end

-- What the LED shows right now: r, g, b, brightness.
local function output()
  local r, g, b, br = value[1], value[2], value[3], value[4]
  if not on then return 0, 0, 0, br end
  local p = PATTERNS[pattern]
  if p == "blink" then
    if (t // 500) % 2 == 1 then return 0, 0, 0, br end
  elseif p == "breathe" then
    -- 3 s cycle, smooth from 0 up to the chosen brightness and back
    local phase = (1 - math.cos((t % 3000) / 3000 * 2 * math.pi)) / 2
    br = math.floor(br * phase + 0.5)
  elseif p == "rainbow" then
    r, g, b = hue((t // 10) % 360) -- one turn every 3.6 s
  end
  return r, g, b, br
end

local function send(r, g, b, br)
  if not led then return end
  if br ~= sent.br then led.brightness(br); sent.br = br end
  if r ~= sent.r or g ~= sent.g or b ~= sent.b then
    led.set(r, g, b); sent.r, sent.g, sent.b = r, g, b
  end
end

local HELP = {
  { "up / down", "pick a row  (; .)" },
  { "left / right", "change it  (, /)" },
  { "  + hold", "repeat" },
  { "  + Shift", "steps of 1 (else 5)" },
  { "Enter", "next pattern" },
  { "Space", "LED off / on" },
  { "L", "limit breaker: 0..255" },
  { "H", "this help" },
  { "Fn + `", "back to the launcher" },
}

local function drawHelp()
  screen.clear(screen.BLACK)
  screen.text(4, 3, "LED help", screen.WHITE, 2)
  for i, line in ipairs(HELP) do
    local y = 24 + (i - 1) * 11
    screen.text(4, y, line[1], screen.YELLOW, 1)
    screen.text(88, y, line[2], screen.WHITE, 1)
  end
  screen.text(4, 126, "any key to go back", screen.DARKGREY, 1)
  screen.show()
end

local function draw(r, g, b, br)
  if help then return drawHelp() end
  screen.clear(screen.BLACK)
  screen.text(4, 3, "RGB LED", screen.WHITE, 2)
  screen.text(100, 7, "Pattern: " .. PATTERNS[pattern], screen.YELLOW, 1)
  if not led then
    screen.text(4, 30, "This firmware has no LED API.", screen.RED, 1)
    screen.text(4, 42, "Check for updates, then try again.", screen.GREY, 1)
    screen.show()
    return
  end

  for i, name in ipairs(ROWS) do
    local y = 26 + (i - 1) * 20
    local sel = i == row
    screen.text(4, y + 3, (sel and ">" or " ") .. name, sel and screen.WHITE or screen.GREY, 1)
    screen.rect(48, y, 110, 14, sel and screen.WHITE or screen.DARKGREY)
    screen.rect(50, y + 2, value[i] * 106 // 255, 10, ROW_COLORS[i], true)
    if i == 4 and not unlimited then -- where the cap is
      local x = 50 + SAFE_MAX * 106 // 255
      screen.line(x, y - 2, x, y + 15, screen.ORANGE)
    end
    screen.text(164, y + 3, tostring(value[i]), sel and screen.WHITE or screen.GREY, 1)
  end
  if unlimited then
    screen.text(4, 107, "LIMIT BREAKER ON: up to 255", screen.RED, 1)
  else
    screen.text(4, 107, "Bright max " .. SAFE_MAX .. "  (L: limit breaker)", screen.ORANGE, 1)
  end

  -- Preview swatch: the color the LED is showing now (brightness not applied,
  -- the screen would only show it as gray).
  screen.rect(190, 26, 46, 64, screen.GREY)
  screen.rect(192, 28, 42, 60, screen.rgb(r, g, b), true)
  screen.text(190, 94, on and ("br " .. br) or "off", screen.GREY, 1)

  screen.text(4, 124, "H help  Enter pattern  Space off", screen.DARKGREY, 1)
  screen.show()
end

local function step(dir, fine)
  value[row] = math.max(0, math.min(maxFor(row), value[row] + dir * (fine and 1 or 5)))
end

function on_start()
  screen.buffered(true)
end

function on_key(k)
  local c = k.char
  if help then help = false return end -- any key closes the help
  if k.up or c == ";" then
    row = (row - 2) % #ROWS + 1
  elseif k.down or c == "." then
    row = row % #ROWS + 1
  elseif k.left or c == "," or c == "<" then
    step(-1, k.shift)
  elseif k.right or c == "/" or c == "?" then
    step(1, k.shift)
  elseif k.enter then
    pattern = pattern % #PATTERNS + 1
    t = 0
  elseif k.space or c == " " then
    on = not on
  elseif c == "l" or c == "L" then
    unlimited = not unlimited
    value[4] = math.min(value[4], maxFor(4)) -- back under the cap when it returns
  elseif c == "h" or c == "H" then
    help = true
  end
end

function on_frame(dt)
  t = t + dt

  -- holding left/right repeats after 400 ms, every 60 ms
  local dir = 0
  if not help then
    if keys.down("left") then dir = -1 elseif keys.down("right") then dir = 1 end
  end
  if dir ~= held then
    held, holdMs = dir, 0
  elseif dir ~= 0 then
    holdMs = holdMs + dt
    if holdMs >= 460 then
      step(dir, keys.down("shift"))
      holdMs = 400
    end
  end

  local r, g, b, br = output()
  send(r, g, b, br)
  draw(r, g, b, br)
end

function on_exit()
  -- The firmware turns the LED off on exit as well; this is just tidy.
  if led then led.set(0, 0, 0) end
end
