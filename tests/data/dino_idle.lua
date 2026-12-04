-- Plays Dino Run's marathon without ever jumping and prints the score at
-- 3:00 and 10:00. The score is read from what the app draws (the top-right
-- number), so the app needs no test hooks. Used by tests/test_dino_marathon.py.
-- usage: lua_run dino_idle.lua apps/dino/main.lua seed
local W, H = 240, 135
local shown -- the score the last frame drew
screen = {
  width = function() return W end, height = function() return H end,
  rgb = function() return 0 end, BLACK = 0, WHITE = 0,
  buffered = function() return true end, show = function() end,
  clear = function() end, rect = function() end, line = function() end,
  text = function(x, y, t)
    if y == 4 and x > W // 2 and t:match("^%-?%d+$") then shown = tonumber(t) end
  end,
  text_width = function(t, s) return #t * 6 * (s or 2) end,
}
sound = { tone = function() end }
local files = { ["settings.txt"] = "color\nmarathon\n" }
storage = {
  read = function(n) return files[n] end,
  write = function(n, v) files[n] = v return true end,
}
keys = { down = function() return false end }
sys = { exit = function() end }

dofile(arg[1])
math.randomseed(tonumber(arg[2]))
on_start()
on_key({ char = "a" }) -- start the run (one hop, then never again)
local marks = {}
for frame = 1, 10 * 60 * 30 do
  on_frame(33)
  if frame == 3 * 60 * 30 or frame == 10 * 60 * 30 then marks[#marks + 1] = shown end
end
print(marks[1], marks[2])
