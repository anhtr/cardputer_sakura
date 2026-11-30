-- Snake
-- version: 0.1
-- category: games
-- Steer with the arrow keys (; , . /) or WASD. Enter restarts.

local CELL, COLS, ROWS, TOP = 8, 30, 15, 15

local snake, dir, nextDir, food
local score, best, alive, stepMs, acc = 0, 0, true, 140, 0

local function occupied(x, y)
  for _, s in ipairs(snake) do
    if s.x == x and s.y == y then return true end
  end
  return false
end

local function placeFood()
  repeat
    food = { x = math.random(0, COLS - 1), y = math.random(0, ROWS - 1) }
  until not occupied(food.x, food.y)
end

local function reset()
  snake = { { x = 10, y = 7 }, { x = 9, y = 7 }, { x = 8, y = 7 } }
  dir, nextDir = { x = 1, y = 0 }, { x = 1, y = 0 }
  score, alive, stepMs, acc = 0, true, 140, 0
  placeFood()
end

local function cell(x, y, color)
  screen.rect(x * CELL + 1, TOP + y * CELL + 1, CELL - 2, CELL - 2, color, true)
end

local function draw()
  screen.clear(screen.BLACK)
  screen.text(4, 3, "Score " .. score, screen.WHITE, 1)
  screen.text(170, 3, "Best " .. best, screen.YELLOW, 1)
  screen.line(0, TOP - 1, screen.width() - 1, TOP - 1, screen.DARKGREY)
  cell(food.x, food.y, screen.RED)
  for i, s in ipairs(snake) do
    cell(s.x, s.y, i == 1 and screen.GREEN or screen.rgb(0, 150, 0))
  end
  if not alive then
    screen.rect(40, 50, 160, 44, screen.NAVY, true)
    screen.text(76, 56, "GAME OVER", screen.WHITE, 2)
    screen.text(62, 80, "Enter to play again", screen.GREY, 1)
  end
  screen.show()
end

local function steer(x, y)
  -- No turning straight back into yourself.
  if x ~= -dir.x or y ~= -dir.y then nextDir = { x = x, y = y } end
end

local function step()
  dir = nextDir
  local head = { x = snake[1].x + dir.x, y = snake[1].y + dir.y }
  local hitWall = head.x < 0 or head.x >= COLS or head.y < 0 or head.y >= ROWS
  if hitWall or occupied(head.x, head.y) then
    alive = false
    sound.tone(150, 300)
    if score > best then
      best = score
      storage.write("best.txt", tostring(best))
    end
    return
  end
  table.insert(snake, 1, head)
  if head.x == food.x and head.y == food.y then
    score = score + 1
    stepMs = math.max(60, stepMs - 4)
    sound.tone(1200, 30)
    placeFood()
  else
    table.remove(snake)
  end
end

function on_start()
  screen.buffered(true)
  best = tonumber(storage.read("best.txt") or "") or 0
  reset()
  draw()
end

function on_key(k)
  if not alive then
    if k.enter then reset() draw() end
    return
  end
  local c = k.char
  if k.up or c == ";" or c == "w" then steer(0, -1)
  elseif k.down or c == "." or c == "s" then steer(0, 1)
  elseif k.left or c == "," or c == "a" then steer(-1, 0)
  elseif k.right or c == "/" or c == "d" then steer(1, 0)
  end
end

function on_frame(dt)
  if not alive then return end
  acc = acc + dt
  local moved = false
  while alive and acc >= stepMs do
    acc = acc - stepMs
    step()
    moved = true
  end
  if moved then draw() end
end
