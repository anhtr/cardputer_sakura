-- LED
-- version: 0.1
-- category: hardware
-- Control the RGB LED by hand: color, brightness and a pattern.
-- Up/down (; .) pick a row, left/right (, /) change it (hold to repeat,
-- Shift for steps of 1). Enter cycles the pattern, Space turns the LED off/on.
-- M switches the picker between RGB and HSV (hue, saturation, and V, which is
-- the LED's brightness). Brightness stops at 128 (about 1/4 of full output)
-- until L turns on the limit breaker, which allows the whole 0..255 range.
-- H shows the help screen.

local PATTERNS = { "solid", "blink", "breathe", "rainbow" }
local SAFE_MAX = 128 -- brightness cap while the limit breaker is off
local BAR_X, BAR_W = 50, 106 -- inside of each bar

local rgb = { 255, 80, 160 }  -- the color sent to the LED (before brightness)
local hs = { 0, 100 }         -- the HSV picker's hue 0..359 and saturation 0..100,
                              -- kept as set so they do not drift through conversions
local bright = 64             -- LED brightness; V in the HSV picker
local mode = "rgb"
local row, pattern, on = 1, 1, true
local unlimited = false              -- limit breaker: brightness may go to 255
local help = false                   -- help screen showing
local t = 0                          -- ms since the pattern started
local held, holdMs = 0, 0            -- arrow held: -1/0/1, and for how long
local sent = {}                      -- last brightness sent to the LED

-- color math -------------------------------------------------------------------

-- h 0..359, s 0..100 at full value -> r, g, b 0..255
local function hsToRgb(h, s)
  local c = s / 100                        -- chroma (value is 1)
  local x = c * (1 - math.abs((h / 60) % 2 - 1))
  local m = 1 - c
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

-- r, g, b 0..255 -> h 0..359, s 0..100, v 0..1
local function rgbToHsv(r, g, b)
  local mx, mn = math.max(r, g, b), math.min(r, g, b)
  local d = mx - mn
  local h = 0
  if d > 0 then
    if mx == r then h = 60 * (((g - b) / d) % 6)
    elseif mx == g then h = 60 * ((b - r) / d + 2)
    else h = 60 * ((r - g) / d + 4) end
  end
  local s = mx > 0 and d / mx or 0
  return math.floor(h + 0.5) % 360, math.floor(s * 100 + 0.5), mx / 255
end

-- state --------------------------------------------------------------------------

local function brightMax() return unlimited and 255 or SAFE_MAX end

-- Rows of the current picker: { key, label, max, step } (Shift: steps of 1).
local function rows()
  if mode == "hsv" then
    return { { "h", "H", 359, 5 }, { "s", "S", 100, 2 }, { "br", "V", brightMax(), 5 } }
  end
  return { { "r", "R", 255, 5 }, { "g", "G", 255, 5 }, { "b", "B", 255, 5 },
    { "br", "Bright", brightMax(), 5 } }
end

local function get(key)
  if key == "br" then return bright
  elseif key == "h" then return hs[1]
  elseif key == "s" then return hs[2]
  elseif key == "r" then return rgb[1]
  elseif key == "g" then return rgb[2]
  else return rgb[3] end
end

local function set(key, v)
  if key == "br" then bright = v
  elseif key == "r" then rgb[1] = v
  elseif key == "g" then rgb[2] = v
  elseif key == "b" then rgb[3] = v
  else
    if key == "h" then hs[1] = v else hs[2] = v end
    rgb[1], rgb[2], rgb[3] = hsToRgb(hs[1], hs[2])
  end
end

local function step(dir, fine)
  local r = rows()[row]
  local v = get(r[1]) + dir * (fine and 1 or r[4])
  if r[1] == "h" then v = v % 360 -- hue wraps around
  else v = math.max(0, math.min(r[3], v)) end
  set(r[1], v)
end

local function toggleMode()
  local onBright = rows()[row][1] == "br"
  if mode == "rgb" then
    -- HSV keeps the color at full value and lets brightness be V. A color
    -- below full value (e.g. 100,50,0) is scaled up to full, and brightness
    -- is lowered to match, so the LED looks the same. The LED's curve is
    -- squared: output = color * ((bright + 1) / 256)^2.
    local h, s, v = rgbToHsv(rgb[1], rgb[2], rgb[3])
    mode = "hsv"
    hs[1], hs[2] = h, s
    rgb[1], rgb[2], rgb[3] = hsToRgb(h, s)
    if v < 1 then
      bright = math.max(0, math.floor((bright + 1) * math.sqrt(v) + 0.5) - 1)
    end
  else
    mode = "rgb"
  end
  local list = rows()
  if onBright or row > #list then row = #list end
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
    r, g, b = hsToRgb((t // 10) % 360, 100) -- one turn every 3.6 s
  end
  return r, g, b, br
end

-- The color is sent every frame, not only when it changes: the LED loses it
-- whenever its power is cut (screen off with G0), and one update is cheap.
local function send(r, g, b, br)
  if not led then return end
  if br ~= sent.br then led.brightness(br); sent.br = br end
  led.set(r, g, b)
end

-- drawing ------------------------------------------------------------------------

local HELP = {
  { "up / down", "pick a row  (; .)" },
  { "left / right", "change it  (, /)" },
  { "  + hold", "repeat" },
  { "  + Shift", "steps of 1" },
  { "M", "RGB / HSV picker" },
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

local BAR_COLORS = { r = screen.RED, g = screen.GREEN, b = screen.BLUE, br = screen.WHITE }

local function drawBar(key, y, sel, v)
  screen.rect(BAR_X - 2, y, BAR_W + 4, 14, sel and screen.WHITE or screen.DARKGREY)
  local max = key == "h" and 359 or key == "s" and 100 or 255
  local fill = v * BAR_W // max
  if key == "h" or key == "s" then
    -- gradient of what this row can reach with the other value as it is now
    for x = 0, BAR_W - 1, 2 do
      local f = x / (BAR_W - 1)
      local h, s = hs[1], hs[2]
      if key == "h" then h = math.floor(f * 359) else s = math.floor(f * 100) end
      screen.rect(BAR_X + x, y + 2, 2, 10, screen.rgb(hsToRgb(h, s)), true)
    end
    local mx = BAR_X + math.min(fill, BAR_W - 1) -- marker at the value
    screen.rect(mx - 1, y, 3, 14, screen.BLACK, true)
    screen.line(mx, y + 1, mx, y + 12, screen.WHITE)
  else
    screen.rect(BAR_X, y + 2, fill, 10, BAR_COLORS[key], true)
  end
  if key == "br" and not unlimited then -- where the cap is
    local x = BAR_X + SAFE_MAX * BAR_W // 255
    screen.line(x, y - 2, x, y + 15, screen.ORANGE)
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

  for i, rw in ipairs(rows()) do
    local y = 26 + (i - 1) * 20
    local sel = i == row
    local v = get(rw[1])
    screen.text(4, y + 3, (sel and ">" or " ") .. rw[2], sel and screen.WHITE or screen.GREY, 1)
    drawBar(rw[1], y, sel, v)
    screen.text(164, y + 3, v .. (rw[1] == "s" and "%" or ""), sel and screen.WHITE or screen.GREY, 1)
  end
  if unlimited then
    screen.text(4, 107, "LIMIT BREAKER ON: up to 255", screen.RED, 1)
  else
    local name = mode == "hsv" and "V" or "Bright"
    screen.text(4, 107, name .. " max " .. SAFE_MAX .. "  (L: limit breaker)", screen.ORANGE, 1)
  end

  -- The HSV picker's color in RGB, in the free row under V.
  if mode == "hsv" then
    screen.text(4, 89, ("= RGB %d,%d,%d  Br %d"):format(rgb[1], rgb[2], rgb[3], bright), screen.GREY, 1)
  end

  -- Preview swatch: the color the LED is showing now (brightness not applied,
  -- the screen would only show it as gray), and its hex code.
  screen.rect(190, 26, 46, 64, screen.GREY)
  screen.rect(192, 28, 42, 60, screen.rgb(r, g, b), true)
  screen.text(192, 94, on and ("#%02X%02X%02X"):format(r, g, b) or "off", screen.GREY, 1)

  screen.text(4, 124, "H help  M " .. (mode == "rgb" and "HSV" or "RGB") .. "  Enter pattern", screen.DARKGREY, 1)
  screen.show()
end

-- callbacks ----------------------------------------------------------------------

function on_start()
  screen.buffered(true)
end

function on_key(k)
  local c = k.char
  if help then help = false return end -- any key closes the help
  local n = #rows()
  if k.up or c == ";" then
    row = (row - 2) % n + 1
  elseif k.down or c == "." then
    row = row % n + 1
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
    bright = math.min(bright, brightMax()) -- back under the cap when it returns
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
