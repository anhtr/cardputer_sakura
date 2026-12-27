-- REC: record, play back and erase short clips.

local P = { title = "REC", every = 150 }

local MAX_VOLUME = 80 -- %: the small speaker can't take all of it for long (issue #53)
local clips, nClips, clipKb, sel, env = {}, 0, 0, 1, nil
local ask

function P.foot()
  if st.state == "recording" then return "SPC stop and save|!DEL throw away" end
  if st.state == "playing" then return "ENT stop|\27\26 volume|\24\25 other clip" end
  return (#clips == 0 and "SPC record" or "SPC rec|ENT play|!DEL erase|!z all") .. "|TAB page"
end

local function loadClips(name)
  clips, nClips, clipKb = mic.clips()
  sel = math.max(1, math.min(sel, #clips))
  for k, c in ipairs(clips) do if c.name == name then sel = k end end
  env = clips[sel] and mic.envelope(clips[sel].name)
end

local function pick(d)
  if #clips == 0 then return end
  sel = (sel - 1 + d) % #clips + 1
  env = mic.envelope(clips[sel].name)
end

local function boost(c) return louder and math.max(0, math.min(48, math.floor(-1 - c.peak))) or 0 end

local function play()
  local c = clips[sel]
  if not c then return end
  local ok, err = mic.play(c.name, boost(c))
  if ok then say() else say(tostring(err), C.red) end
  st = mic.status()
end

local function record()
  local ok, err = mic.record()
  if ok then say() else say(err == "starting" and "the mic needs a second" or tostring(err), C.orange) end
  st = mic.status()
end

local function endRecord(erase)
  local name = st.name
  local ok, err = mic.record(false, erase)
  if not ok then say(tostring(err), C.red) elseif erase then say("thrown away", C.orange) else say("saved", C.green) end
  st = mic.status()
  loadClips(name)
end

-- The outline of a clip, 234 pixels for its `long` steps (at most 234). `at`: how
-- much of it was played, 0 to 1.
local function drawOutline(e, long, peak, at)
  screen.rect(1, 12, 238, 36, C.dim)
  if not e or #e == 0 then return end
  local top = math.max(1, 255 + math.floor(2 * peak)) -- fills the box, however quiet
  for x = 0, 233 do
    local v = e:byte(x * long // 234 + 1)
    if not v then break end
    local h = math.min(15, math.floor(15 * 10 ^ ((v - top) / 40) + 0.5))
    screen.line(3 + x, 30 - h, 3 + x, 30 + h, at and x > at * 234 and C.dim or C.green)
  end
end

local function clipGain(c) return c.auto and "auto" or string.format("%+gdB", c.gain) end

local function drawRecording()
  local e = mic.envelope()
  drawOutline(e, 234, st.peak or -60)
  local x = 3 + math.min(233, (st.ms or 0) * 234 // 10000)
  screen.line(x, 13, x, 46, C.red)
  screen.text(2, 54, string.format("%.1f s", (st.ms or 0) / 1000), C.red, 3)
  text(122, 54, st.name:gsub("%.wav$", ""), C.white)
  text(122, 64, "stops at 10 s", C.lgrey)
  x = pair(2, 86, "PEAK", string.format("%.0f dBFS", st.peak or -127))
  pair(x, 86, "CLIPPED", tostring(st.clipped or 0), (st.clipped or 0) > 0 and C.red or C.white)
  x = pair(2, 97, "MADE WITH", string.format("%s, %g kHz", s.auto and "auto" or string.format("%+g dB", totalGain()), s.rate / 1000))
  text(x, 97, (st.kb or 0) .. " KB", C.lgrey)
  text(2, 113, "Ask people before you record them.", C.orange)
end

function P.draw()
  if st.state == "recording" then drawRecording(); return end
  if #clips == 0 then
    screen.text(18, 24, "No recordings", C.lgrey, 2)
    text(18, 52, "Space starts one, up to 10 s long.", C.white)
    text(18, 68, "Kept in /mic_clips on the SD card,", C.lgrey)
    text(18, 78, "never synced to GitHub.", C.green)
    text(18, 100, "Ask people before you record them.", C.orange)
    return
  end
  local c, playing = clips[sel], st.state == "playing"
  local at = playing and (st.total_ms or 0) > 0 and st.ms / st.total_ms or nil
  drawOutline(env, env and #env or 1, c.peak, at)
  if at then
    local x = 3 + math.floor(233 * at)
    screen.line(x, 13, x, 46, C.white)
  end
  text(2, 51, "CLIP", C.grey)
  text(68, 51, "LENGTH", C.grey)
  text(116, 51, "SIZE", C.grey)
  text(170, 51, "MADE WITH", C.grey)
  local first = math.max(1, math.min(sel - 2, #clips - 4))
  for n = 0, 4 do
    local r, y = clips[first + n], 61 + n * 10
    if not r then break end
    local here = first + n == sel
    if here then screen.rect(0, y - 1, 240, 9, C.dim, true) end
    local color = here and C.white or C.lgrey
    text(2, y, r.name:gsub("%.wav$", ""), here and playing and C.green or color)
    text(68, y, string.format("%4.1f s", r.ms / 1000), color)
    text(116, y, string.format("%3d KB", r.kb), color)
    text(170, y, r.rate > 0 and clipGain(r) .. " " .. khz(r.rate) or "unreadable", r.rate > 0 and color or C.red)
  end
  rule(111)
  if playing then
    local x = pair(2, 114, "PLAYING", string.format("%.1f of %.1f s", (st.ms or 0) / 1000, (st.total_ms or 0) / 1000), C.green)
    if boost(c) > 0 then x = text(x - 2, 114, string.format("+%ddB", boost(c)), C.yellow) + 6 end
    x = text(x, 114, "VOL", C.lgrey) + 4
    screen.rect(x, 114, 32, 7, C.dim)
    screen.rect(x + 1, 115, 30 * volume // MAX_VOLUME, 5, C.cyan, true)
  else
    local x = pair(2, 114, nClips == 1 and "CLIP" or "CLIPS", nClips .. ", " .. clipKb .. " KB")
    x = pair(x, 114, "PEAK", string.format("%.0f", c.peak))
    x = tag(x, 114, "n", C.yellow)
    text(x + 3, 114, louder and string.format("+%ddB", boost(c)) or "as is", C.white)
  end
  if not ask then return end
  screen.rect(14, 60, 212, 49, C.black, true)
  screen.rect(14, 60, 212, 49, C.red)
  screen.rect(15, 61, 210, 47, C.red)
  local one = ask == "one"
  text(24, 66, one and string.format("Erase %s (%.1f s)?", c.name:gsub("%.wav$", ""), c.ms / 1000)
    or string.format(nClips == 1 and "Erase the only clip (%d KB)?" or "Erase all clips (%d KB)?", clipKb), C.white)
  text(24, 78, (one or nClips == 1) and "It can't be brought back." or "They can't be brought back.", C.orange)
  local x = tag(24, 94, "ENT", C.red)
  x = text(x + 3, 94, one and "erase" or "erase all", C.white)
  x = tag(x + 8, 94, "any other key", C.yellow)
  text(x + 3, 94, "keep", C.white)
end

-- True if the key was one of this page's.
function P.key(k, c, arrow)
  if ask then
    if k.enter then
      local n, err
      if ask == "one" then n, err = mic.erase(clips[sel].name) else n, err = mic.erase_all() end
      if n then say("erased", C.green) else say(tostring(err), C.red) end
      loadClips()
    end
    ask = nil
    return true
  end
  local del = k.backspace or k.delete
  if st.state == "recording" then
    if c == " " then endRecord(false) elseif del then endRecord(true) else say("recording", C.orange) end
    return true
  end
  if st.state == "playing" then
    if arrow == "left" or arrow == "right" then
      volume = math.max(0, math.min(MAX_VOLUME, volume + (arrow == "right" and 10 or -10)))
      sound.volume(volume * 255 // 100)
    elseif arrow then
      mic.play()
      pick(arrow == "up" and -1 or 1)
      play()
    else
      mic.play() -- any other key stops it
      st = mic.status()
      return not k.tab
    end
    return true
  end
  if c == " " then record()
  elseif k.enter then play()
  elseif del then if #clips > 0 then ask = "one" end
  elseif c == "z" then if #clips > 0 then ask = "all" end
  elseif c == "n" then louder = not louder
  elseif arrow then if arrow == "up" or arrow == "left" then pick(-1) else pick(1) end
  else return false end
  return true
end

-- A recording that ended by itself.
function P.changed(was)
  if was ~= "recording" then return false end
  say(st.error ~= "" and st.error or "10 s: saved", st.error ~= "" and C.red or C.green)
  loadClips(st.name)
  return true
end

function P.enter()
  sound.volume(volume * 255 // 100)
  loadClips()
end

return P
