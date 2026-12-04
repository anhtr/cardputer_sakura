-- Dino Run
-- version: 0.1
-- category: games
-- Endless runner: jump over cacti and dodge birds. Any key jumps (hold it
-- for a higher jump) except Fn, Shift, Ctrl, Opt, Alt and Tab. Esc (`) quits.

local W, H = 240, 135
local GROUND = 116          -- y of the ground line; the dino stands on it
local DINO_X = 18
local PX = 2                -- every sprite pixel is drawn as a 2x2 block

-- Physics, in pixels and milliseconds.
local JUMP_V = 0.50         -- take-off speed (up)
local CUT_V = 0.20          -- upward speed left when the key is let go early
local GRAVITY = 0.0024
local SPEED_START = 0.14    -- 140 px/s
local SPEED_MAX = 0.34
local SPEED_GAIN = 0.0000025 -- per ms

local C_SKY = screen.rgb(18, 22, 34)
local C_DINO = screen.rgb(120, 210, 120)
local C_EYE = screen.rgb(18, 22, 34)
local C_CACTUS = screen.rgb(60, 160, 90)
local C_BIRD = screen.rgb(230, 150, 90)
local C_GROUND = screen.rgb(200, 170, 120)
local C_PEBBLE = screen.rgb(130, 110, 80)
local C_CLOUD = screen.rgb(55, 62, 80)
local C_TEXT = screen.rgb(220, 220, 220)
local C_HI = screen.rgb(150, 150, 160)

-- Sprites: rows of '#' (body) and 'o' (eye). Turned into runs of rectangles
-- once, so drawing a sprite takes a few calls instead of one per pixel.
local function sprite(rows)
  local runs, w = {}, 0
  for y, row in ipairs(rows) do
    if #row > w then w = #row end
    local x = 1
    while x <= #row do
      local c = row:sub(x, x)
      if c ~= "." then
        local s = x
        while x + 1 <= #row and row:sub(x + 1, x + 1) == c do x = x + 1 end
        runs[#runs + 1] = { s - 1, y - 1, x - s + 1, c }
      end
      x = x + 1
    end
  end
  return { runs = runs, w = w * PX, h = #rows * PX }
end

local BODY = {
  ".......#####",
  "......##o###",
  "......######",
  "......###...",
  "......#####.",
  "#....####...",
  "##..######..",
  "#########.#.",
  ".#######....",
  "..######....",
  "...####.....",
}
local function dinoFrame(legs)
  local rows = {}
  for i, r in ipairs(BODY) do rows[i] = r end
  rows[#rows + 1] = legs[1]
  rows[#rows + 1] = legs[2]
  return sprite(rows)
end
local DINO_RUN = {
  dinoFrame({ "...#..##....", "...##......." }),
  dinoFrame({ "...##..#....", ".......##..." }),
}
local DINO_AIR = dinoFrame({ "...#..#.....", "...##.##...." })

local BIRD = {
  sprite({
    "....#.......",
    "....##......",
    "..#.###.....",
    ".#########..",
    "######.####.",
    "......####..",
  }),
  sprite({
    "............",
    "............",
    "..#.........",
    ".#########..",
    "######.####.",
    "....###.....",
    "....##......",
    "....#.......",
  }),
}

local function drawSprite(s, x, y, color)
  for _, r in ipairs(s.runs) do
    screen.rect(x + r[1] * PX, y + r[2] * PX, r[3] * PX, PX,
      r[4] == "o" and C_EYE or color, true)
  end
end

-- Game state -----------------------------------------------------------

local state            -- "ready", "run", "over"
local dinoY, dinoV, airMs, jumpKey
local speed, dist, score, best, lastMilestone
local obstacles, nextGap, clouds, pebbles
local animMs, overMs

local function rnd(a, b) return a + math.random() * (b - a) end

local function reset()
  dinoY, dinoV, airMs, jumpKey = 0, 0, 0, nil
  speed, dist, score, lastMilestone = SPEED_START, 0, 0, 0
  obstacles, nextGap = {}, 120
  animMs, overMs = 0, 0
  clouds = {}
  for i = 1, 3 do
    clouds[i] = { x = rnd(0, W), y = rnd(18, 60), w = math.random(14, 26) }
  end
  pebbles = {}
  for i = 1, 14 do
    pebbles[i] = { x = rnd(0, W), y = GROUND + math.random(3, 14), w = math.random(1, 3) }
  end
end

local function onGround() return dinoY <= 0 and dinoV <= 0 end

local function jump(key)
  if onGround() then
    dinoV, airMs, jumpKey = JUMP_V, 0, key
    sound.tone(880, 25)
  end
end

local function spawn(startX)
  local o = { x = startX }
  if score >= 250 and math.random() < 0.3 then
    o.kind = "bird"
    o.w, o.h = 24, 16
    -- Low birds must be jumped; high ones fly over a running dino (and hit a
    -- jumping one).
    o.y = (math.random() < 0.5) and (GROUND - 18) or (GROUND - 44)
  else
    o.kind = "cactus"
    local big = math.random() < 0.4
    o.n = math.random(1, (score >= 100) and 3 or 2)
    if big and o.n == 3 then o.n = 2 end
    o.cw = big and 10 or 7
    o.h = big and 26 or 18
    o.w = o.n * o.cw + (o.n - 1) * 2
    o.y = GROUND - o.h
  end
  obstacles[#obstacles + 1] = o
  -- Room to land and jump again; more of it at higher speed.
  local airTime = 2 * JUMP_V / GRAVITY
  local minGap = math.floor(speed * airTime * 0.9) + o.w + 20
  nextGap = math.random(minGap, math.floor(minGap * 1.9))
end

local function hit(ax, ay, aw, ah, bx, by, bw, bh)
  return ax < bx + bw and bx < ax + aw and ay < by + bh and by < ay + ah
end

local function dinoTop()
  return GROUND - DINO_RUN[1].h - math.floor(dinoY)
end

local function collides(o)
  local top = dinoTop()
  -- Two boxes, a bit smaller than the sprite: head and body.
  local headX, headY, headW, headH = DINO_X + 13, top + 1, 10, 9
  local bodyX, bodyY, bodyW, bodyH = DINO_X + 3, top + 10, 15, 14
  local ox, oy, ow, oh = math.floor(o.x) + 2, o.y + 2, o.w - 4, o.h - 3
  return hit(headX, headY, headW, headH, ox, oy, ow, oh)
      or hit(bodyX, bodyY, bodyW, bodyH, ox, oy, ow, oh)
end

local function gameOver()
  state, overMs = "over", 0
  sound.tone(160, 250)
  if score > best then
    best = score
    storage.write("best.txt", tostring(best))
  end
end

local function update(dt)
  animMs = animMs + dt
  speed = math.min(SPEED_MAX, speed + SPEED_GAIN * dt)
  local dx = speed * dt
  dist = dist + dx
  score = math.floor(dist / 12)
  if score >= lastMilestone + 100 then
    lastMilestone = score - score % 100
    sound.tone(1320, 40)
  end

  -- Dino: a jump goes higher while its key is held.
  if not onGround() then
    airMs = airMs + dt
    if jumpKey and dinoV > CUT_V and not keys.down(jumpKey) then
      dinoV = CUT_V
      jumpKey = nil
    end
    dinoY = dinoY + dinoV * dt - GRAVITY * dt * dt / 2
    dinoV = dinoV - GRAVITY * dt
    if dinoY <= 0 then dinoY, dinoV, jumpKey = 0, 0, nil end
  end

  -- Scenery moves slower than the ground.
  for _, c in ipairs(clouds) do
    c.x = c.x - dx * 0.25
    if c.x + c.w < 0 then c.x, c.y, c.w = W + rnd(0, 60), rnd(18, 60), math.random(14, 26) end
  end
  for _, p in ipairs(pebbles) do
    p.x = p.x - dx
    if p.x + p.w < 0 then p.x, p.y = W + rnd(0, 20), GROUND + math.random(3, 14) end
  end

  local rightmost = 0
  for i = #obstacles, 1, -1 do
    local o = obstacles[i]
    o.x = o.x - dx * (o.kind == "bird" and 1.12 or 1)
    if o.x + o.w < 0 then
      table.remove(obstacles, i)
    else
      if o.x + o.w > rightmost then rightmost = o.x + o.w end
      if collides(o) then gameOver() return end
    end
  end
  if W - rightmost >= nextGap then spawn(W + 2) end
end

-- Drawing --------------------------------------------------------------

local function pad(n) return string.format("%05d", n) end

local function drawCactus(o)
  local x0 = math.floor(o.x)
  for i = 0, o.n - 1 do
    local x = x0 + i * (o.cw + 2)
    local trunkW = (o.cw >= 10) and 4 or 3
    local tx = x + (o.cw - trunkW) // 2
    screen.rect(tx, o.y, trunkW, o.h, C_CACTUS, true)
    local armY = o.y + o.h // 3
    screen.rect(x, armY, 2, o.h // 3, C_CACTUS, true)
    screen.rect(x, armY + o.h // 3 - 2, tx - x, 2, C_CACTUS, true)
    screen.rect(x + o.cw - 2, armY - 3, 2, o.h // 3, C_CACTUS, true)
    screen.rect(tx + trunkW, armY + o.h // 3 - 5, x + o.cw - tx - trunkW, 2, C_CACTUS, true)
  end
end

local function draw()
  screen.clear(C_SKY)
  for _, c in ipairs(clouds) do
    local x, y = math.floor(c.x), math.floor(c.y)
    screen.rect(x, y + 3, c.w, 4, C_CLOUD, true)
    screen.rect(x + 4, y, c.w - 10, 4, C_CLOUD, true)
  end

  screen.line(0, GROUND, W - 1, GROUND, C_GROUND)
  for _, p in ipairs(pebbles) do
    screen.rect(math.floor(p.x), p.y, p.w, 1, C_PEBBLE, true)
  end

  for _, o in ipairs(obstacles) do
    if o.kind == "bird" then
      local f = BIRD[(animMs // 160) % 2 + 1]
      drawSprite(f, math.floor(o.x), o.y, C_BIRD)
    else
      drawCactus(o)
    end
  end

  local dino
  if state == "run" and onGround() then
    dino = DINO_RUN[(animMs // 90) % 2 + 1]
  elseif state == "ready" then
    dino = DINO_RUN[1]
  else
    dino = DINO_AIR
  end
  drawSprite(dino, DINO_X, dinoTop(), state == "over" and screen.rgb(220, 90, 90) or C_DINO)

  local s = pad(score)
  screen.text(W - 4 - screen.text_width(s, 1), 4, s, C_TEXT, 1)
  if best > 0 then
    local h = "HI " .. pad(best)
    screen.text(W - 16 - screen.text_width(s, 1) - screen.text_width(h, 1), 4, h, C_HI, 1)
  end

  if state == "ready" then
    local t = "Press any key to jump"
    screen.text((W - screen.text_width(t, 1)) // 2, 50, t, C_TEXT, 1)
    local q = "Esc (`) quits"
    screen.text((W - screen.text_width(q, 1)) // 2, 64, q, C_HI, 1)
  elseif state == "over" then
    local t = "GAME OVER"
    screen.text((W - screen.text_width(t, 2)) // 2, 42, t, C_TEXT, 2)
    if overMs >= 600 then
      local r = "Press any key to restart"
      screen.text((W - screen.text_width(r, 1)) // 2, 66, r, C_HI, 1)
    end
  end
  screen.show()
end

-- Lifecycle ------------------------------------------------------------

-- Which key was pressed, as a keys.down() name, or nil when the press should
-- not jump (only Fn, Shift, Ctrl, Opt, Alt or Tab).
local function jumpKeyOf(k)
  local c = k.char
  if c and c ~= "\t" then return c:lower() end
  if k.enter then return "enter" end
  if k.space then return "space" end
  if k.backspace or k.delete then return "backspace" end
  if k.up then return "up" end
  if k.down then return "down" end
  if k.left then return "left" end
  if k.right then return "right" end
  return nil
end

function on_start()
  screen.buffered(true)
  best = tonumber(storage.read("best.txt") or "") or 0
  state = "ready"
  reset()
  draw()
end

function on_key(k)
  if k.char == "`" or k.char == "\27" then
    sys.exit()
    return
  end
  local key = jumpKeyOf(k)
  if not key then return end
  if state == "ready" then
    state = "run"
    jump(key)
  elseif state == "run" then
    jump(key)
  elseif state == "over" and overMs >= 600 then
    reset()
    state = "run"
  end
end

function on_frame(dt)
  if state == "run" then
    -- Small steps keep the jump arc the same at any frame rate.
    while dt > 0 and state == "run" do
      local step = math.min(dt, 17)
      update(step)
      dt = dt - step
    end
  elseif state == "over" then
    overMs = overMs + dt
  end
  draw()
end
