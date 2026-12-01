-- LED
-- version: 0.2
-- category: hardware
-- Control the RGB LED by hand: color, brightness and a pattern.
-- Up/down (; .) pick a row, left/right (, /) change it (hold to repeat,
-- Shift for steps of 1). Enter cycles the pattern, Space turns the LED off/on.
-- M switches the picker between RGB and HSL (hue, saturation, lightness).
-- Brightness stops at 128 (about 1/4 of full output) until L turns on the
-- limit breaker, which allows the whole 0..255 range. H shows the help screen.

local PATTERNS = { "solid", "blink", "breathe", "rainbow" }
local SAFE_MAX = 128 -- brightness cap while the limit breaker is off
local BAR_X, BAR_W = 50, 106 -- inside of each bar

-- Rows of each picker: label, max, step (Shift: 1).
local PICKERS = {
  rgb = { { "R", 255, 5 }, { "G", 255, 5 }, { "B", 255, 5 } },
  hsl = { { "H", 359, 5 }, { "S", 100, 2 }, { "L", 100, 2 } },
}

local rgb = { 255, 80, 160 }  -- the color sent to the LED
local hsl = { 0, 100, 50 }    -- the HSL picker's own values (kept, not derived, so they do not drift)
local bright = 64
local mode = "rgb"
local row, pattern, on = 1, 1, true
local unlimited = false              -- limit breaker: brightness may go to 255
local help = false                   -- help screen showing
local t = 0                          -- ms since the pattern started
local held, holdMs = 0, 0            -- arrow held: -1/0/1, and for how long
local sent = {}                      -- last values sent to the LED

-- color math -------------------------------------------------------------------

-- h 0..359, s and l 0..100 -> r, g, b 0..255
local function hslToRgb(h, s, l)
  s, l = s / 100, l / 100
  local c = (1 - math.abs(2 * l - 1)) * s
  local x = c * (1 - math.abs((h / 60) % 2 - 1))
  local m = l - c / 2
  local r, g, b
  if h < 60 then r, g, b = c, x, 0
  elseif h < 120 then r, g, b = x, c, 0
  elseif h < 180 then r, g, b = 0, c, x
  elseif h < 240 then r, g, b = 0, x, c
  elseif h < 300 then r, g, b = x, 0, c
  else r, g, b = c, 0, x end
  local function byte(v) return math.max(0, math.min(255, math.floor((v + m) * 255 + 0.5))) end
  return byte(r), byte(g), byte(b)
end

-- r, g, b 0..255 -> h 0..359, s and l 0..100
local function rgbToHsl(r, g, b)
  r, g, b = r / 255, g / 255, b / 255
  local mx, mn = math.max(r, g, b), math.min(r, g, b)
  local l = (mx + mn) / 2
  local d = mx - mn
  local h, s = 0, 0
  if d > 0 then
    s = d / (1 - math.abs(2 * l - 1))
    if mx == r then h = 60 * (((g - b) / d) % 6)
    elseif mx == g then h = 60 * ((b - r) / d + 2)
    else h = 60 * ((r - g) / d + 4) end
  end
  return math.floor(h + 0.5) % 360, math.floor(s * 100 + 0.5), math.floor(l * 100 + 0.5)
end

-- state --------------------------------------------------------------------------

local function rows()
  local list = {}
  for i, r in ipairs(PICKERS[mode]) do list[i] = r end
  list[4] = { "Bright", unlimited and 255 or SAFE_MAX, 5 }
  return list
end

local function get(i)
  if i == 4 then return bright end
  return (mode == "rgb" and rgb or hsl)[i]
end

local function set(i, v)
  if i == 4 then bright = v return end
  if mode == "rgb" then
    rgb[i] = v
  else
    hsl[i] = v
    rgb[1], rgb[2], rgb[3] = hslToRgb(hsl[1], hsl[2], hsl[3])
  end
end

local function step(dir, fine)
  local r = rows()[row]
  local v = get(row) + dir * (fine and 1 or r[3])
  if row == 1 and mode == "hsl" then v = v % 360 -- hue wraps around
  else v = math.max(0, math.min(r[2], v)) end
  set(row, v)
end

local function toggleMode()
  if mode == "rgb" then
    mode = "hsl"
    hsl[1], hsl[2], hsl[3] = rgbToHsl(rgb[1], rgb[2], rgb[3])
  else
    mode = "rgb"
  end
end

-- What the LED shows right now: r, g, b, brightness.
local function output()
  local r, g, b, br = rgb[1], rgb[2], rgb[3], bright
  if not on then return 0, 0, 0, br end
  local p = PATTERNS[pattern]
  if p == "blink" then
    if (t // 500) % 2 == 1 then return 0, 0, 0, br end
  elseif p == "breathe" then
    -- 3 s cycle, smooth from 0 up to the chosen brightness and back
    local phase = (1 - math.cos((t % 3000) / 3000 * 2 * math.pi)) / 2
    br = math.floor(br * phase + 0.5)
  elseif p == "rainbow" then
    r, g, b = hslToRgb((t // 10) % 360, 100, 50) -- one turn every 3.6 s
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

-- drawing ------------------------------------------------------------------------

local HELP = {
  { "up / down", "pick a row  (; .)" },
  { "left / right", "change it  (, /)" },
  { "  + hold", "repeat" },
  { "  + Shift", "steps of 1" },
  { "M", "RGB / HSL picker" },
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
    local y = 22 + (i - 1) * 10
    screen.text(4, y, line[1], screen.YELLOW, 1)
    screen.text(88, y, line[2], screen.WHITE, 1)
  end
  screen.text(4, 126, "any key to go back", screen.DARKGREY, 1)
  screen.show()
end

-- Color of the bar for HSL row i at position f (0..1) along it, with the
-- other two values as they are now.
local function hslBarColor(i, f)
  local h, s, l = hsl[1], hsl[2], hsl[3]
  if i == 1 then h = math.floor(f * 359)
  elseif i == 2 then s = math.floor(f * 100)
  else l = math.floor(f * 100) end
  return screen.rgb(hslToRgb(h, s, l))
end

local function drawBar(i, y, sel, max, v)
  screen.rect(BAR_X - 2, y, BAR_W + 4, 14, sel and screen.WHITE or screen.DARKGREY)
  local fill = v * BAR_W // max
  if mode == "hsl" and i <= 3 then
    for x = 0, BAR_W - 1, 2 do -- gradient, 2 px per step
      screen.rect(BAR_X + x, y + 2, 2, 10, hslBarColor(i, x / (BAR_W - 1)), true)
    end
    local mx = BAR_X + math.min(fill, BAR_W - 1) -- marker at the value
    screen.rect(mx - 1, y, 3, 14, screen.BLACK, true)
    screen.line(mx, y + 1, mx, y + 12, screen.WHITE)
  else
    local colors = { screen.RED, screen.GREEN, screen.BLUE, screen.WHITE }
    screen.rect(BAR_X, y + 2, fill, 10, colors[i], true)
  end
end

local function draw(r, g, b, br)
  if help then return drawHelp() end
  screen.clear(screen.BLACK)
  screen.text(4, 3, "LED", screen.WHITE, 2)
  screen.text(44, 7, mode:upper(), screen.CYAN, 1)
  screen.text(100, 7, "Pattern: " .. PATTERNS[pattern], screen.YELLOW, 1)
  if not led then
    screen.text(4, 30, "This firmware has no LED API.", screen.RED, 1)
    screen.text(4, 42, "Check for updates, then try again.", screen.GREY, 1)
    screen.show()
    return
  end

  for i, r in ipairs(rows()) do
    local y = 26 + (i - 1) * 20
    local sel = i == row
    local v = get(i)
    screen.text(4, y + 3, (sel and ">" or " ") .. r[1], sel and screen.WHITE or screen.GREY, 1)
    drawBar(i, y, sel, i == 4 and 255 or r[2], v)
    if i == 4 and not unlimited then -- where the cap is
      local x = BAR_X + SAFE_MAX * BAR_W // 255
      screen.line(x, y - 2, x, y + 15, screen.ORANGE)
    end
    local unit = (mode == "hsl" and (i == 2 or i == 3)) and "%" or ""
    screen.text(164, y + 3, v .. unit, sel and screen.WHITE or screen.GREY, 1)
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

  screen.text(4, 124, "H help  M " .. (mode == "rgb" and "HSL" or "RGB") .. "  Enter pattern", screen.DARKGREY, 1)
  screen.show()
end

-- callbacks ----------------------------------------------------------------------

function on_start()
  screen.buffered(true)
end

function on_key(k)
  local c = k.char
  if help then help = false return end -- any key closes the help
  if k.up or c == ";" then
    row = (row - 2) % 4 + 1
  elseif k.down or c == "." then
    row = row % 4 + 1
  elseif k.left or c == "," or c == "<" then
    step(-1, k.shift)
  elseif k.right or c == "/" or c == "?" then
    step(1, k.shift)
  elseif k.enter then
    pattern = pattern % #PATTERNS + 1
    t = 0
  elseif k.space or c == " " then
    on = not on
  elseif c == "m" or c == "M" then
    toggleMode()
  elseif c == "l" or c == "L" then
    unlimited = not unlimited
    bright = math.min(bright, rows()[4][2]) -- back under the cap when it returns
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
