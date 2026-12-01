-- LED
-- version: 0.2
-- category: hardware
-- Control the RGB LED by hand: color and a pattern.
-- The LED has three chips (red, green, blue), each driven 0..255. The RGB
-- picker sets those values exactly; the HSV picker (M) works them out from
-- hue, saturation and V, the value of the brightest chip. Each chip stops at
-- 64 (about 1/4 of full output) until L turns on the limit breaker, which
-- allows the whole 0..255 range.
-- S adds a screen brightness slider: the backlight and the LED share their
-- power pin, so a dimmer screen starves the LED. Turning it off puts the
-- screen back at full.
-- Up/down (; .) pick a row, left/right (, /) change it (hold to repeat,
-- Shift for steps of 1). Enter cycles the pattern, Space turns the LED off/on.
-- H shows the help screen. Everything but the help screen is saved to the SD
-- card and comes back the next time the app opens.

local PATTERNS = { "solid", "blink", "breathe", "rainbow" }
local SAFE_MAX = 64 -- per chip while the limit breaker is off
local BAR_X, BAR_W = 50, 106 -- inside of each bar
local STATE_FILE = "state.txt"
local SAVE_DELAY_MS = 500 -- while a held arrow repeats, save this long after it stops

local rgb = { 32, 32, 32 }    -- exactly what is sent to the LED
local hsv = { 0, 0, 32 }      -- the HSV picker's values: hue 0..359, saturation
                              -- 0..100, V 0..255; kept as set so they do not drift
local mode = "rgb"
local row, pattern, on = 1, 1, true
local unlimited = false              -- limit breaker: chips may go to 255
local scrOn, scr = false, 255        -- screen brightness slider shown, and its level
local help = false                   -- help screen showing (never saved)
local t = 0                          -- ms since the pattern started
local held, holdMs = 0, 0            -- arrow held: -1/0/1, and for how long
local saveIn = nil                   -- ms until the next save, nil when saved

local function cap() return unlimited and 255 or SAFE_MAX end

-- color math -------------------------------------------------------------------

-- h 0..359, s 0..100, v 0..255 -> r, g, b 0..255
local function hsvToRgb(h, s, v)
  local c = v * s / 100                    -- chroma
  local x = c * (1 - math.abs((h / 60) % 2 - 1))
  local m = v - c
  local r, g, b
  if h < 60 then r, g, b = c, x, 0
  elseif h < 120 then r, g, b = x, c, 0
  elseif h < 180 then r, g, b = 0, c, x
  elseif h < 240 then r, g, b = 0, x, c
  elseif h < 300 then r, g, b = x, 0, c
  else r, g, b = c, 0, x end
  local function byte(n) return math.max(0, math.min(255, math.floor(n + m + 0.5))) end
  return byte(r), byte(g), byte(b)
end

-- r, g, b 0..255 -> h 0..359, s 0..100, v 0..255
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
  return math.floor(h + 0.5) % 360, math.floor(s * 100 + 0.5), mx
end

-- The same hue at full value, for the screen: the LED at 64 is plainly lit,
-- but 64,0,0 on the screen is near black.
local function vivid(r, g, b)
  local mx = math.max(r, g, b)
  if mx == 0 then return 0, 0, 0 end
  return r * 255 // mx, g * 255 // mx, b * 255 // mx
end

-- Limit back on: bring the color under the cap without changing its hue. In
-- HSV the HSV values lead (V is clamped, RGB follows), so the next HSV edit
-- does not jump; in RGB all chips are scaled down together.
local function applyCap()
  if mode == "hsv" then
    if hsv[3] > SAFE_MAX then
      hsv[3] = SAFE_MAX
      rgb[1], rgb[2], rgb[3] = hsvToRgb(hsv[1], hsv[2], hsv[3])
    end
    return
  end
  local mx = math.max(rgb[1], rgb[2], rgb[3])
  if mx > SAFE_MAX then
    for i = 1, 3 do rgb[i] = (rgb[i] * SAFE_MAX + mx // 2) // mx end
  end
end

-- saved state ----------------------------------------------------------------------

local function save()
  saveIn = nil
  storage.write(STATE_FILE, table.concat({
    "version=1",
    "mode=" .. mode,
    ("rgb=%d,%d,%d"):format(rgb[1], rgb[2], rgb[3]),
    ("hsv=%d,%d,%d"):format(hsv[1], hsv[2], hsv[3]),
    "row=" .. row,
    "pattern=" .. pattern,
    "on=" .. (on and 1 or 0),
    "unlimited=" .. (unlimited and 1 or 0),
    "scron=" .. (scrOn and 1 or 0),
    "scr=" .. scr,
  }, "\n") .. "\n")
end

-- Saved at once, so a crash right after a change loses nothing (the runtime
-- skips on_exit when the app errors). Only hold-repeat waits, to avoid an SD
-- write every 60 ms; it is saved as soon as the key is let go.
local function changed(repeating)
  if repeating then saveIn = SAVE_DELAY_MS else save() end
end

-- Anything missing or out of range keeps its default.
local function load()
  local data = storage.read(STATE_FILE)
  if not data then return end
  local f = {}
  for k, v in data:gmatch("(%w+)=([^\n]*)") do f[k] = v end
  local function int(s, lo, hi)
    local n = math.tointeger(tonumber(s))
    if n and n >= lo and n <= hi then return n end
  end
  local function triple(s, his)
    local a, b, c = (s or ""):match("^(%d+),(%d+),(%d+)$")
    a, b, c = int(a, 0, his[1]), int(b, 0, his[2]), int(c, 0, his[3])
    if a and b and c then return a, b, c end
  end
  unlimited = f.unlimited == "1"
  if f.mode == "rgb" or f.mode == "hsv" then mode = f.mode end
  -- The color as one unit. RGB is what the LED shows, so it wins; HSV is
  -- kept as saved only when both are there (they were saved together), else
  -- worked out from the one that is.
  local r, g, b = triple(f.rgb, { 255, 255, 255 })
  local h, s, v = triple(f.hsv, { 359, 100, 255 })
  if r and h then
    rgb[1], rgb[2], rgb[3], hsv[1], hsv[2], hsv[3] = r, g, b, h, s, v
  elseif r then
    rgb[1], rgb[2], rgb[3] = r, g, b
    hsv[1], hsv[2], hsv[3] = rgbToHsv(r, g, b)
  elseif h then
    hsv[1], hsv[2], hsv[3] = h, s, v
    rgb[1], rgb[2], rgb[3] = hsvToRgb(h, s, v)
  end
  if not unlimited then applyCap() end -- never come back above the cap
  pattern = int(f.pattern, 1, #PATTERNS) or pattern
  on = f.on ~= "0"
  scrOn = f.scron == "1"
  scr = int(f.scr, 1, 255) or scr
  row = int(f.row, 1, scrOn and 4 or 3) or row
end

-- rows ------------------------------------------------------------------------------

-- Rows on screen: { label, min, max, step } (Shift: steps of 1). The screen
-- row covers the backlight's whole range in its finest step: each level
-- 1..255 is a different PWM duty (0 is off, so the screen would be black).
local function rows()
  local list
  if mode == "hsv" then
    list = { { "H", 0, 359, 5 }, { "S", 0, 100, 2 }, { "V", 0, cap(), 5 } }
  else
    list = { { "R", 0, cap(), 5 }, { "G", 0, cap(), 5 }, { "B", 0, cap(), 5 } }
  end
  if scrOn then list[4] = { "Screen", 1, 255, 5 } end
  return list
end

local function get(i)
  if i == 4 then return scr end
  return (mode == "hsv" and hsv or rgb)[i]
end

local function step(dir, fine, repeating)
  local r = rows()[row]
  local v = get(row) + dir * (fine and 1 or r[4])
  if mode == "hsv" and row == 1 then v = v % 360 -- hue wraps around
  else v = math.max(r[2], math.min(r[3], v)) end
  if row == 4 then
    scr = v
    screen.brightness(scr)
  elseif mode == "hsv" then
    hsv[row] = v
    rgb[1], rgb[2], rgb[3] = hsvToRgb(hsv[1], hsv[2], hsv[3])
  else
    rgb[row] = v
  end
  changed(repeating)
end

local function toggleMode()
  if mode == "rgb" then
    mode = "hsv"
    hsv[1], hsv[2], hsv[3] = rgbToHsv(rgb[1], rgb[2], rgb[3]) -- the LED stays as it is
  else
    mode = "rgb"
  end
end

local function toggleScreenSlider()
  scrOn = not scrOn
  if scrOn then
    screen.brightness(scr)
    row = 4
  else
    screen.brightness(255) -- back to full: the LED gets its power all the time
    if row == 4 then row = 3 end
  end
end

-- LED -----------------------------------------------------------------------------

-- What the LED shows right now.
local function output()
  local r, g, b = rgb[1], rgb[2], rgb[3]
  if not on then return 0, 0, 0 end
  local p = PATTERNS[pattern]
  if p == "blink" then
    if (t // 500) % 2 == 1 then return 0, 0, 0 end
  elseif p == "breathe" then
    -- 3 s cycle, smooth from off up to the chosen color and back
    local phase = (1 - math.cos((t % 3000) / 3000 * 2 * math.pi)) / 2
    r, g, b = math.floor(r * phase + 0.5), math.floor(g * phase + 0.5), math.floor(b * phase + 0.5)
  elseif p == "rainbow" then
    -- full saturation, as bright as the chosen color's brightest chip
    r, g, b = hsvToRgb((t // 10) % 360, 100, math.max(r, g, b)) -- one turn every 3.6 s
  end
  return r, g, b
end

-- The color is sent every frame, not only when it changes: the LED loses it
-- whenever its power is cut (screen off with G0, or a dim backlight).
local function send(r, g, b)
  if led then led.set(r, g, b) end
end

-- drawing ------------------------------------------------------------------------

local HELP = {
  { "up / down", "pick a row  (; .)" },
  { "left / right", "change it (hold, Shift: 1)" },
  { "M", "RGB / HSV picker" },
  { "S", "screen brightness slider" },
  { "Enter", "next pattern" },
  { "Space", "LED off / on" },
  { "L", "limit breaker: 0..255" },
  { "H", "this help" },
  { "Fn + `", "back (settings are kept)" },
}

local function drawHelp()
  screen.clear(screen.BLACK)
  screen.text(4, 3, "LED help", screen.WHITE, 2)
  for i, line in ipairs(HELP) do
    local y = 24 + (i - 1) * 11
    screen.text(4, y, line[1], screen.YELLOW, 1)
    screen.text(82, y, line[2], screen.WHITE, 1)
  end
  screen.text(4, 126, "any key to go back", screen.DARKGREY, 1)
  screen.show()
end

local BAR_COLORS = { screen.RED, screen.GREEN, screen.BLUE }

-- Bars always span 0..255 (0..359 for hue, 0..100 for saturation), so the cap
-- line sits at the same place in both pickers.
local function drawBar(i, y, sel, v)
  local gradient = mode == "hsv" and i <= 2
  local max = gradient and (i == 1 and 359 or 100) or 255
  screen.rect(BAR_X - 2, y, BAR_W + 4, 14, sel and screen.WHITE or screen.DARKGREY)
  local fill = v * BAR_W // max
  if gradient then
    -- what this row can reach with the other values as they are (shown vivid)
    for x = 0, BAR_W - 1, 2 do
      local f = x / (BAR_W - 1)
      local h, s = hsv[1], hsv[2]
      if i == 1 then h = math.floor(f * 359) else s = math.floor(f * 100) end
      screen.rect(BAR_X + x, y + 2, 2, 10, screen.rgb(hsvToRgb(h, s, 255)), true)
    end
    local mx = BAR_X + math.min(fill, BAR_W - 1) -- marker at the value
    screen.rect(mx - 1, y, 3, 14, screen.BLACK, true)
    screen.line(mx, y + 1, mx, y + 12, screen.WHITE)
  elseif i == 4 then
    screen.rect(BAR_X, y + 2, fill, 10, screen.YELLOW, true)
  else
    screen.rect(BAR_X, y + 2, fill, 10, mode == "hsv" and screen.WHITE or BAR_COLORS[i], true)
    if not unlimited then -- where the cap is
      local x = BAR_X + SAFE_MAX * BAR_W // 255
      screen.line(x, y - 2, x, y + 15, screen.ORANGE)
    end
  end
end

local function draw(r, g, b)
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
    local v = get(i)
    screen.text(4, y + 3, (sel and ">" or " ") .. rw[1], sel and screen.WHITE or screen.GREY, 1)
    drawBar(i, y, sel, v)
    screen.text(164, y + 3, v .. ((mode == "hsv" and i == 2) and "%" or ""),
      sel and screen.WHITE or screen.GREY, 1)
  end
  if mode == "hsv" and not scrOn then -- the chip values HSV works out to
    screen.text(4, 89, ("= RGB %d,%d,%d"):format(rgb[1], rgb[2], rgb[3]), screen.GREY, 1)
  end
  if unlimited then
    screen.text(4, 107, "LIMIT BREAKER ON: up to 255", screen.RED, 1)
  else
    screen.text(4, 107, "Max " .. SAFE_MAX .. " per chip  (L: limit breaker)", screen.ORANGE, 1)
  end

  -- Preview: the hue the LED shows now, drawn at full value (the screen cannot
  -- show how bright the LED is), and the exact values sent, in hex.
  screen.rect(190, 26, 46, 64, screen.GREY)
  screen.rect(192, 28, 42, 60, screen.rgb(vivid(r, g, b)), true)
  screen.text(192, 94, on and ("#%02X%02X%02X"):format(r, g, b) or "off", screen.GREY, 1)

  screen.text(4, 124, "H help  M " .. (mode == "rgb" and "HSV" or "RGB") .. "  S screen  Enter pattern",
    screen.DARKGREY, 1)
  screen.show()
end

-- callbacks ----------------------------------------------------------------------

function on_start()
  screen.buffered(true)
  load()
  if led then led.brightness(255) end -- no scaling: led.set values go out as they are
  if scrOn then screen.brightness(scr) end -- after the LED raised it to full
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
    step(-1, k.shift, false)
    return
  elseif k.right or c == "/" or c == "?" then
    step(1, k.shift, false)
    return
  elseif k.enter then
    pattern = pattern % #PATTERNS + 1
    t = 0
  elseif k.space or c == " " then
    on = not on
  elseif c == "m" or c == "M" then
    toggleMode()
  elseif c == "s" or c == "S" then
    toggleScreenSlider()
  elseif c == "l" or c == "L" then
    unlimited = not unlimited
    if not unlimited then applyCap() end
  elseif c == "h" or c == "H" then
    help = true
    return
  else
    return
  end
  changed()
end

function on_frame(dt)
  t = t + dt

  -- holding left/right repeats after 400 ms, every 60 ms
  local dir = 0
  if not help then
    if keys.down("left") then dir = -1 elseif keys.down("right") then dir = 1 end
  end
  if dir ~= held then
    if saveIn then save() end -- the repeat stopped
    held, holdMs = dir, 0
  elseif dir ~= 0 then
    holdMs = holdMs + dt
    if holdMs >= 460 then
      step(dir, keys.down("shift"), true)
      holdMs = 400
    end
  end

  if saveIn then
    saveIn = saveIn - dt
    if saveIn <= 0 then save() end
  end

  local r, g, b = output()
  send(r, g, b)
  draw(r, g, b)
end

function on_exit()
  if saveIn then save() end
  -- The firmware turns the LED off and restores the backlight on exit as
  -- well; this is just tidy.
  if led then led.set(0, 0, 0) end
end
