-- Hello
-- version: 0.1
-- category: dev
-- A tiny starter app. Copy this folder to start a new one.
-- The first comment line is the name shown in the launcher. The second is
-- the app version: bump the minor number (0.1 -> 0.2) when adding a feature.

local count = 0
local last = "nothing yet"

local function draw()
  screen.clear(screen.BLACK)
  screen.text(8, 8, "Hello, Cardputer!", screen.GREEN, 2)
  screen.text(8, 34, "Keys pressed: " .. count, screen.WHITE, 2)
  screen.text(8, 54, "Last key: " .. last, screen.YELLOW, 2)
  local used, limit = sys.memory()
  screen.text(8, 86, string.format("Battery %d%%   Lua memory %dK of %dK",
    sys.battery(), used // 1024, limit // 1024), screen.GREY, 1)
  screen.text(8, 98, "Wi-Fi: " .. (net.connected() and "connected" or "offline"), screen.GREY, 1)
  screen.text(8, 122, "Fn+Esc to go back", screen.DARKGREY, 1)
end

function on_start()
  draw()
end

function on_key(k)
  count = count + 1
  if k.char then
    last = k.char
  elseif k.enter then
    last = "Enter"
  elseif k.backspace then
    last = "Backspace"
  else
    last = "(special key)"
  end
  sound.tone(880, 30)
  draw()
end
