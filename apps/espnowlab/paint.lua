-- Draws a page without a screen buffer and without flashing: it keeps a list of what is
-- on the screen, and sends only what is different in the next picture.
--
-- A screen buffer (screen.buffered) takes 32 KB in one piece. With Wi-Fi on there is
-- often no such piece left, and HTTPS needs the memory more. Clearing the screen and
-- drawing it all again without a buffer is a flash each time.
--
-- text() and box() only note what a picture is made of; paint() compares and sends. Boxes
-- are filled. What comes later lies on top. Nothing may lie on top of a text.

local BLACK = screen.BLACK
-- A picture is three lists: place (x, y, width, height in a byte each), color, and the text or false.
local old, new = { {}, {}, {}, n = 0 }, { {}, {}, {}, n = 0 }

local function add(x, y, w, h, color, str)
  local n = new.n + 1
  new.n, new[1][n], new[2][n], new[3][n] = n, x | y << 8 | w << 16 | h << 24, color, str
end

function text(x, y, str, color)
  if str ~= "" then add(x, y, #str * 6, 8, color, str) end
  return x + #str * 6
end

function box(x, y, w, h, color) add(x, y, w, h, color, false) end

local function place(p) return p & 255, p >> 8 & 255, p >> 16 & 255, p >> 24 & 255 end

-- Draws the part of the new picture that lies in one area.
local function repaint(x, y, w, h)
  local from, ground = 1, BLACK
  for k = new.n, 1, -1 do -- start at the last box that covers all of it
    local bx, by, bw, bh = place(new[1][k])
    if not new[3][k] and bx <= x and by <= y and bx + bw >= x + w and by + bh >= y + h then
      from, ground = k + 1, new[2][k]
      break
    end
  end
  screen.rect(x, y, w, h, ground, true)
  for k = from, new.n do
    local bx, by, bw, bh = place(new[1][k])
    if bx < x + w and by < y + h and bx + bw > x and by + bh > y then
      local color, str = new[2][k], new[3][k]
      if str then
        local first = math.max(0, (x - bx) // 6)
        screen.text(bx + first * 6, by, str:sub(first + 1, (x + w - 1 - bx) // 6 + 1), color, 1)
      else
        local left, top = math.max(x, bx), math.max(y, by)
        screen.rect(left, top, math.min(x + w, bx + bw) - left, math.min(y + h, by + bh) - top, color, true)
      end
    end
  end
end

-- Calls draw(), which makes the new picture, and sends what changed. `all`: the screen
-- doesn't show the old one any more.
function paint(draw, all)
  new.n = 0
  draw()
  local changed, kept, at = {}, {}, 1 -- areas to repaint; what stays of the old picture
  if not all then
    local open = {}                   -- new parts that the old picture doesn't have
    for k = 1, new.n do
      local p, color, str = new[1][k], new[2][k], new[3][k]
      local found
      for j = 0, old.n - 1 do -- most often it is the next one
        local i = (at + j - 1) % old.n + 1
        if old[1][i] == p and old[2][i] == color and old[3][i] == str and not kept[i] then found = i; break end
      end
      if found then kept[found], at = true, found + 1 else open[#open + 1] = k end
    end
    for _, k in ipairs(open) do
      local p, color, str = new[1][k], new[2][k], new[3][k]
      local x, y, w, h = place(p)
      local was
      if str then -- a text of the same color in the same place: only some letters may differ
        for i = 1, old.n do
          if old[3][i] and not kept[i] and old[1][i] & 65535 == p & 65535 and old[2][i] == color then
            kept[i], was = true, old[3][i]
            break
          end
        end
      end
      if was then
        local from
        for c = 1, math.max(#str, #was) + 1 do
          if str:byte(c) ~= was:byte(c) then from = from or c
          elseif from then
            changed[#changed + 1] = x + (from - 1) * 6 | y << 8 | (c - from) * 6 << 16 | 8 << 24
            from = nil
          end
        end
      else
        changed[#changed + 1] = p
      end
    end
    for i = 1, old.n do if not kept[i] then changed[#changed + 1] = old[1][i] end end
  end
  if all or #changed > 48 then
    for y = 0, 130, 10 do -- in strips, so never all dark at once, and only where something changed
      local touched = all
      for _, p in ipairs(changed) do
        local _, top, _, h = place(p)
        if top < y + 10 and top + h > y then touched = true break end
      end
      if touched then repaint(0, y, 240, math.min(10, 135 - y)) end
    end
  else
    for _, p in ipairs(changed) do repaint(place(p)) end
  end
  old, new = new, old
end
