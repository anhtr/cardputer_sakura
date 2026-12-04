-- Dino Run
-- version: 0.3
-- category: games
-- Endless runner: jump over cacti and dodge birds. Any key jumps (hold it
-- for a higher jump) except Fn, Shift, Ctrl, Opt, Alt and Tab. Tab changes
-- the look, Ctrl the difficulty (between runs). Esc (`) quits.

local W, H = 240, 135
local GROUND = 116          -- y of the ground line; the dino stands on it
local DINO_X = 18
local PX = 2                -- every sprite pixel is drawn as a 2x2 block

-- Physics, in pixels and milliseconds.
local JUMP_V = 0.45         -- take-off speed (up); peak about 63 px
local CUT_V = 0.20          -- upward speed left when the key is let go early
local GRAVITY = 0.0016      -- about 0.56 s in the air: slow levels need the hang time
local AIR_MS = 2 * JUMP_V / GRAVITY
local MARATHON_MARK_MS = 3 * 60 * 1000

-- Difficulty. gapMin/gapMax scale the room left after each obstacle; trio is
-- the distance (in points) from which cacti come in groups of three; tallMax
-- caps a group of tall cacti. Tuned with a bot that jumps at a set timing
-- error: hard survives about half the error normal does (development notes).
local LEVELS = {
  { id = "easy", name = "EASY", speed0 = 0.11, speedMax = 0.24, gain = 0.0000015,
    gapMin = 1.3, gapMax = 2.2, trio = 999999, tall = 0.25, tallMax = 1, birdFrom = 400, bird = 0.2,
    file = "best_easy.txt" },
  { id = "normal", name = "NORMAL", speed0 = 0.14, speedMax = 0.34, gain = 0.0000025,
    gapMin = 1.0, gapMax = 1.9, trio = 100, tall = 0.4, tallMax = 2, birdFrom = 250, bird = 0.3,
    file = "best.txt" },
  { id = "hard", name = "HARD", speed0 = 0.20, speedMax = 0.46, gain = 0.000004,
    gapMin = 0.8, gapMax = 1.5, trio = 0, tall = 0.5, tallMax = 3, birdFrom = 100, bird = 0.4,
    file = "best_hard.txt" },
  -- Marathon: every kind of obstacle, and a hit only costs points. Its speed
  -- moves to a random level between easy's start and hard's top every 15 to
  -- 25 s, and the gaps follow it: easy's when slow, hard's when fast.
  { id = "marathon", name = "MARATHON", speed0 = 0.14, speedMax = 0.46, gain = 0,
    gapMin = 1.0, gapMax = 1.9, trio = 0, tall = 0.45, tallMax = 3, birdFrom = 100, bird = 0.35,
    vary = { lo = 0.11, hi = 0.46, minMs = 15000, maxMs = 25000, rate = 0.00005 },
    file = "best_marathon.txt", file3 = "best_marathon_3min.txt" },
}

-- Looks, cycled with Tab. Color first: it is the default.
local function gray(v) return screen.rgb(v, v, v) end
local LOOKS = {
  { id = "color", name = "COLOR",
    sky = screen.rgb(18, 22, 34), dino = screen.rgb(120, 210, 120), dead = screen.rgb(220, 90, 90),
    cactus = screen.rgb(60, 160, 90), bird = screen.rgb(230, 150, 90),
    ground = screen.rgb(200, 170, 120), pebble = screen.rgb(130, 110, 80),
    cloud = screen.rgb(55, 62, 80), text = screen.rgb(220, 220, 220), dim = screen.rgb(150, 150, 160),
    plus = screen.rgb(120, 210, 120), minus = screen.rgb(220, 90, 90) },
  { id = "bw", name = "BLACK & WHITE",
    sky = screen.BLACK, dino = screen.WHITE, dead = screen.WHITE, cactus = screen.WHITE,
    bird = screen.WHITE, ground = screen.WHITE, pebble = screen.WHITE, cloud = nil,
    text = screen.WHITE, dim = screen.WHITE, plus = screen.WHITE, minus = screen.WHITE },
  { id = "inverted", name = "INVERTED",
    sky = screen.WHITE, dino = screen.BLACK, dead = screen.BLACK, cactus = screen.BLACK,
    bird = screen.BLACK, ground = screen.BLACK, pebble = screen.BLACK, cloud = nil,
    text = screen.BLACK, dim = screen.BLACK, plus = screen.BLACK, minus = screen.BLACK },
  { id = "gray", name = "GRAYSCALE",
    sky = gray(28), dino = gray(215), dead = gray(110), cactus = gray(150), bird = gray(175),
    ground = gray(185), pebble = gray(105), cloud = gray(60), text = gray(230), dim = gray(150),
    plus = gray(230), minus = gray(150) },
  { id = "invgray", name = "INVERTED GRAY",
    sky = gray(227), dino = gray(40), dead = gray(145), cactus = gray(105), bird = gray(80),
    ground = gray(70), pebble = gray(150), cloud = gray(195), text = gray(25), dim = gray(105),
    plus = gray(25), minus = gray(105) },
}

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

-- State ----------------------------------------------------------------

local look, level, L, P            -- indexes, and the current tables
local best = {}                    -- best score per level id
local best3 = 0                    -- marathon: best score at 3:00
local state                        -- "ready", "run", "over", "ended"
local dinoY, dinoV, jumpKey
local speed, dist, bonus, score, lastMilestone
local runMs, mark3, savedBest
local speedTarget, shiftMs          -- marathon: where the speed is heading, and when it next changes
local markDist                     -- distance at the last obstacle passed or hit
local obstacles, nextGap, clouds, pebbles, popups
local animMs, overMs, hitMs
local toast, toastMs
local tabWas = false
local ctrlDown, ctrlClean = false, false -- Ctrl held; and nothing else pressed with it

local function rnd(a, b) return a + math.random() * (b - a) end

local function readNum(name)
  return tonumber(storage.read(name) or "") or 0
end

local function saveSettings()
  storage.write("settings.txt", LOOKS[look].id .. "\n" .. LEVELS[level].id .. "\n")
end

local function loadSettings()
  look, level = 1, 2
  local s = storage.read("settings.txt") or ""
  local l, d = s:match("^(%S+)%s+(%S+)")
  for i, v in ipairs(LOOKS) do if v.id == l then look = i end end
  for i, v in ipairs(LEVELS) do if v.id == d then level = i end end
  P, L = LOOKS[look], LEVELS[level]
end

local function showToast(text)
  toast, toastMs = text, 1200
end

local function reset()
  dinoY, dinoV, jumpKey = 0, 0, nil
  speed, dist, bonus, score, lastMilestone = L.speed0, 0, 0, 0, 0
  runMs, mark3, savedBest = 0, nil, best[L.id]
  markDist = 0
  speedTarget = L.speed0
  shiftMs = L.vary and L.vary.minMs or 0
  obstacles, nextGap, popups = {}, 120, {}
  animMs, overMs, hitMs = 0, 0, 0
  clouds = {}
  for i = 1, 3 do
    clouds[i] = { x = rnd(0, W), y = rnd(22, 60), w = math.random(14, 26) }
  end
  pebbles = {}
  for i = 1, 14 do
    pebbles[i] = { x = rnd(0, W), y = GROUND + math.random(3, 14), w = math.random(1, 3) }
  end
end

local function onGround() return dinoY <= 0 and dinoV <= 0 end

local function jump(key)
  if onGround() then
    dinoV, jumpKey = JUMP_V, key
    sound.tone(880, 25)
  end
end

-- Points for getting past an obstacle (lost instead on a hit in marathon).
local function spawn(startX)
  local o = { x = startX }
  local run = math.floor(dist / 12) -- unlocks go by distance: a marathon score can fall
  if run >= L.birdFrom and math.random() < L.bird then
    o.kind, o.w, o.h, o.bonus = "bird", 24, 16, 25
    -- Low birds must be jumped; high ones fly over a running dino (and hit a
    -- jumping one).
    o.y = (math.random() < 0.5) and (GROUND - 18) or (GROUND - 44)
  else
    o.kind = "cactus"
    local tall = math.random() < L.tall
    o.n = math.random(1, (run >= L.trio) and 3 or 2)
    if tall and o.n > L.tallMax then o.n = L.tallMax end
    o.cw = tall and 10 or 7
    o.h = tall and 26 or 18
    o.w = o.n * o.cw + (o.n - 1) * 2
    o.y = GROUND - o.h
    o.bonus = (tall and 15 or 10) + 5 * (o.n - 1)
  end
  obstacles[#obstacles + 1] = o
  -- Room to land and jump again; more of it at higher speed.
  local gMin, gMax = L.gapMin, L.gapMax
  local v = L.vary
  if v then
    -- Easy's gaps at the slowest speed, hard's at the fastest.
    local t = math.max(0, math.min(1, (speed - v.lo) / (v.hi - v.lo)))
    gMin = LEVELS[1].gapMin + (LEVELS[3].gapMin - LEVELS[1].gapMin) * t
    gMax = LEVELS[1].gapMax + (LEVELS[3].gapMax - LEVELS[1].gapMax) * t
  end
  local minGap = math.floor(speed * AIR_MS * 0.9 * gMin) + o.w + 20
  nextGap = math.random(minGap, math.floor(minGap * gMax / gMin))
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

local function saveBest()
  if score > best[L.id] then
    best[L.id] = score
  end
  if best[L.id] ~= savedBest then
    storage.write(L.file, tostring(best[L.id]))
    savedBest = best[L.id]
  end
end

local function gameOver()
  state, overMs = "over", 0
  sound.tone(160, 250)
  saveBest()
end

local function endMarathon()
  state, overMs = "ended", 0
  dinoY, dinoV, jumpKey = 0, 0, nil -- land, so the results text stays clear
  sound.tone(660, 120)
  saveBest()
end

local function popup(text, good)
  popups[#popups + 1] = { text = text, good = good, ms = 700 }
end

local function update(dt)
  animMs = animMs + dt
  runMs = runMs + dt
  if hitMs > 0 then hitMs = hitMs - dt end
  local v = L.vary
  if v then
    shiftMs = shiftMs - dt
    if shiftMs <= 0 then
      shiftMs = math.random(v.minMs, v.maxMs)
      local old = speedTarget
      repeat speedTarget = rnd(v.lo, v.hi) until math.abs(speedTarget - old) >= 0.08
      showToast(speedTarget > old and "Faster!" or "Slower...")
    end
    local step = v.rate * dt
    if speed < speedTarget then speed = math.min(speedTarget, speed + step)
    else speed = math.max(speedTarget, speed - step) end
  else
    speed = math.min(L.speedMax, speed + L.gain * dt)
  end
  local dx = speed * dt
  dist = dist + dx
  local distPts = math.floor(dist / 12)
  score = distPts + bonus
  if distPts >= lastMilestone + 100 then
    lastMilestone = distPts - distPts % 100
    sound.tone(1320, 40)
    if L.id == "marathon" then saveBest() end -- save as you go: power can drop
  end
  if L.id == "marathon" then
    if score > best[L.id] then best[L.id] = score end
    if not mark3 and runMs >= MARATHON_MARK_MS then
      mark3 = score
      if mark3 > best3 then
        best3 = mark3
        storage.write(L.file3, tostring(best3))
      end
      showToast("3:00  " .. string.format("%05d", mark3))
    end
  end

  -- Dino: a jump goes higher while its key is held.
  if not onGround() then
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
    if c.x + c.w < 0 then c.x, c.y, c.w = W + rnd(0, 60), rnd(22, 60), math.random(14, 26) end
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
      if not o.done then
        if collides(o) then
          if L.id ~= "marathon" then gameOver() return end
          -- Marathon hit: 0.57 of the obstacle's bonus, and the distance
          -- points run since the last obstacle. Tuned by simulation so a
          -- player who never jumps nets about zero (development notes).
          local cost = math.floor(o.bonus * 0.57 + 0.5) + math.floor((dist - markDist) / 12)
          o.done, markDist = true, dist
          bonus = bonus - cost
          hitMs = 700
          sound.tone(200, 120)
          popup("-" .. cost, false)
        elseif o.x + o.w < DINO_X + 3 then
          o.done, markDist = true, dist
          bonus = bonus + o.bonus
          popup("+" .. o.bonus, true)
        end
      end
    end
  end
  score = distPts + bonus
  -- Once the last obstacle is fully on screen, queue the next one nextGap
  -- behind it, off-screen (at high speed the gap is wider than the screen).
  if rightmost <= W + 2 then spawn(math.max(W + 2, rightmost + nextGap)) end
end

-- Drawing --------------------------------------------------------------

local function pad(n) return string.format("%05d", n) end

local function clock(ms)
  local s = ms // 1000
  return string.format("%d:%02d", s // 60, s % 60)
end

local function center(y, t, color, scale)
  scale = scale or 1
  screen.text((W - screen.text_width(t, scale)) // 2, y, t, color, scale)
end

local function drawSprite(s, x, y, color)
  for _, r in ipairs(s.runs) do
    screen.rect(x + r[1] * PX, y + r[2] * PX, r[3] * PX, PX,
      r[4] == "o" and P.sky or color, true)
  end
end

local function drawCactus(o)
  local c = P.cactus
  local x0 = math.floor(o.x)
  for i = 0, o.n - 1 do
    local x = x0 + i * (o.cw + 2)
    local trunkW = (o.cw >= 10) and 4 or 3
    local tx = x + (o.cw - trunkW) // 2
    screen.rect(tx, o.y, trunkW, o.h, c, true)
    local armY = o.y + o.h // 3
    screen.rect(x, armY, 2, o.h // 3, c, true)
    screen.rect(x, armY + o.h // 3 - 2, tx - x, 2, c, true)
    screen.rect(x + o.cw - 2, armY - 3, 2, o.h // 3, c, true)
    screen.rect(tx + trunkW, armY + o.h // 3 - 5, x + o.cw - tx - trunkW, 2, c, true)
  end
end

local function drawHud()
  local s = pad(score)
  local sx = W - 4 - screen.text_width(s, 1)
  screen.text(sx, 4, s, P.text, 1)
  local h = "HI " .. pad(best[L.id])
  screen.text(sx - 12 - screen.text_width(h, 1), 4, h, P.dim, 1)
  local left = L.name
  if L.id == "marathon" and state ~= "ready" then left = left .. " " .. clock(runMs) end
  screen.text(4, 4, left, P.dim, 1)
end

local function draw()
  screen.clear(P.sky)
  -- Clouds only while running: on the other screens text sits where they fly.
  if P.cloud and state == "run" then
    for _, c in ipairs(clouds) do
      local x, y = math.floor(c.x), math.floor(c.y)
      screen.rect(x, y + 3, c.w, 4, P.cloud, true)
      screen.rect(x + 4, y, c.w - 10, 4, P.cloud, true)
    end
  end

  screen.line(0, GROUND, W - 1, GROUND, P.ground)
  for _, p in ipairs(pebbles) do
    screen.rect(math.floor(p.x), p.y, p.w, 1, P.pebble, true)
  end

  for _, o in ipairs(obstacles) do
    if o.kind == "bird" then
      drawSprite(BIRD[(animMs // 160) % 2 + 1], math.floor(o.x), o.y, P.bird)
    else
      drawCactus(o)
    end
  end

  local dino
  if state == "run" and onGround() then
    dino = DINO_RUN[(animMs // 90) % 2 + 1]
  elseif state == "ready" or state == "ended" then
    dino = DINO_RUN[1]
  else
    dino = DINO_AIR
  end
  -- A marathon hit makes the dino blink (seen in every look) and go red.
  local blinkOff = hitMs > 0 and (hitMs // 100) % 2 == 1
  if not blinkOff then
    local color = (state == "over" or hitMs > 0) and P.dead or P.dino
    drawSprite(dino, DINO_X, dinoTop(), color)
  end

  for _, p in ipairs(popups) do
    local y = dinoTop() - 12 - (700 - p.ms) // 40
    screen.text(DINO_X + 4, y, p.text, p.good and P.plus or P.minus, 1)
  end

  drawHud()

  local hint = "Ctrl: " .. L.name .. "   Tab: " .. P.name
  if state == "ready" then
    center(40, "Press any key to jump", P.text)
    center(54, hint, P.dim)
    if L.id == "marathon" then center(68, "Best at 3:00  " .. pad(best3), P.dim) end
    center(82, "Esc (`) quits", P.dim)
  elseif state == "over" then
    center(34, "GAME OVER", P.text, 2)
    if overMs >= 600 then
      center(58, "Press any key to restart", P.dim)
      center(72, hint, P.dim)
    end
  elseif state == "ended" then
    center(20, "RUN ENDED", P.text, 2)
    center(42, "Score " .. pad(score) .. "   at 3:00 " .. (mark3 and pad(mark3) or "-----"), P.text)
    center(54, "Best   " .. pad(best[L.id]) .. "   at 3:00 " .. pad(best3), P.dim)
    if overMs >= 600 then
      center(68, "Press any key for a new run", P.dim)
      center(80, hint, P.dim)
    end
  elseif L.id == "marathon" and state == "run" and runMs < 4000 then
    center(28, "Ctrl ends the run", P.dim)
  end

  if toast then center(16, toast, P.text) end
  screen.show()
end

-- Input ----------------------------------------------------------------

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

local function cycleLook()
  look = look % #LOOKS + 1
  P = LOOKS[look]
  saveSettings()
  showToast("Look: " .. P.name)
end

local function cycleLevel()
  level = level % #LEVELS + 1
  L = LEVELS[level]
  saveSettings()
  state = "ready"
  reset()
end

local function ctrlAction()
  if state == "run" then
    if L.id == "marathon" then endMarathon() end
  elseif state == "ready" or overMs >= 600 then
    cycleLevel()
  end
end

local function clearBest()
  best[L.id], savedBest = 0, 0
  storage.write(L.file, "0")
  if L.file3 then
    best3 = 0
    storage.write(L.file3, "0")
  end
  sound.tone(440, 80)
  showToast("High score cleared")
end

function on_start()
  screen.buffered(true)
  for _, lv in ipairs(LEVELS) do best[lv.id] = readNum(lv.file) end
  best3 = readNum(LEVELS[4].file3)
  loadSettings()
  state = "ready"
  reset()
  draw()
end

function on_key(k)
  if k.char == "`" or k.char == "\27" then
    sys.exit()
    return
  end
  -- Hidden: Ctrl+Opt+Alt+Enter clears this level's best score.
  if k.enter and k.ctrl and k.opt and k.alt then
    clearBest()
    ctrlClean = false
    return
  end
  -- Tab acts once per press: held modifiers ride along on other key events.
  local tabNew = k.tab and not tabWas
  tabWas = k.tab
  if tabNew then cycleLook() end
  -- Ctrl acts when it is let go, and only if nothing else was pressed while
  -- it was held, so the shortcut above never changes the level by accident.
  if k.ctrl then
    if not ctrlDown then ctrlDown, ctrlClean = true, true end
    if k.char or k.enter or k.space or k.backspace or k.delete or k.tab or k.alt
        or k.opt or k.shift or k.fn or k.up or k.down or k.left or k.right then
      ctrlClean = false
    end
  end

  local key = jumpKeyOf(k)
  if not key then return end
  if state == "ready" then
    state = "run"
    jump(key)
  elseif state == "run" then
    jump(key)
  elseif (state == "over" or state == "ended") and overMs >= 600 then
    reset()
    state = "run"
  end
end

function on_frame(dt)
  -- No key event comes when a modifier is let go: read it here.
  tabWas = keys.down("tab")
  if ctrlDown and not keys.down("ctrl") then
    ctrlDown = false
    if ctrlClean then ctrlAction() end
  end
  if toast then
    toastMs = toastMs - dt
    if toastMs <= 0 then toast = nil end
  end
  for i = #popups, 1, -1 do
    popups[i].ms = popups[i].ms - dt
    if popups[i].ms <= 0 then table.remove(popups, i) end
  end
  if state == "run" then
    -- Small steps keep the jump arc the same at any frame rate.
    while dt > 0 and state == "run" do
      local step = math.min(dt, 17)
      update(step)
      dt = dt - step
    end
  else
    overMs = overMs + dt
  end
  draw()
end

function on_exit()
  if state == "run" and L.id == "marathon" then saveBest() end
end
