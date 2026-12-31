-- ME: our name and key, sending, sounds, and how the radio is doing.

local P = { title = "ME", foot = "a say hello|TAB page|? help" }
local typing -- the name while it is typed

local function row(y, key, label, value, color)
  if key then tag(2, y, key, C.yellow) end
  text(12, y, label, C.lgrey)
  text(72, y, value, color or C.white)
end

function P.draw()
  local c = mesh.count
  row(14, "n", "NAME", typing and typing .. "_" or mesh.name, typing and C.yellow or C.white)
  row(24, nil, "KEY", (mesh.pub:sub(1, 8):gsub(".", function(b) return ("%02X"):format(b:byte()) end)) .. "...", C.lgrey)
  row(34, "s", "SENDING", mesh.armed and "on: the antenna is on" or "off: only listening", mesh.armed and C.green or C.orange)
  row(44, "k", "SOUND", beeps and "on" or "off")
  now()
  row(54, nil, "CLOCK", clockSet and (sys.utc():sub(1, 16):gsub("T", " ")) .. " UTC" or "a guess: use Wi-Fi once", clockSet and C.white or C.orange)
  rule(66)
  row(70, nil, "RADIO", ("%.3f MHz, SF%d, %g kHz"):format(RADIO.freq, RADIO.sf, RADIO.bw))
  row(80, nil, "POWER", RADIO.power .. " dBm: the most allowed")
  row(90, nil, "SIGNAL", signal and ("%.0f dBm, %.1f dB over noise"):format(signal.rssi, signal.snr) or "nothing heard yet")
  row(100, nil, "HEARD", ("%d packets, %d messages"):format(c.heard, c.public + c.private))
  row(110, nil, "SENT", ("%d, %d passed on, %d receipts"):format(c.sent, c.passed_on, c.delivered))
end

local function typeKey(k, char)
  if k.enter then
    local name = typing:match("^ *(.-) *$")
    if name ~= "" then mesh.name = name; saveMe(); say("say hello to tell others", C.green) end
    typing = nil
    beep(880, 40)
  elseif k.delete then typing = ""
  elseif k.backspace then typing = typing:sub(1, -2)
  -- The signs that MeshCore refuses in a name; ":" ends the name in the Public channel.
  elseif char and char:find("^[%w _.+=!#&()/'\"%-]$") and #typing < mesh.MAX_NAME then typing = typing .. char
  else buzz() end
end

function P.key(k, char)
  local c = char and char:lower()
  if typing then typeKey(k, char)
  elseif c == "n" then typing = mesh.name
  elseif c == "a" then sayHello()
  elseif c == "s" then toggleSending()
  elseif c == "k" then beeps = not beeps; beep(900, 60); saveMe()
  else return false end
  return true
end

function P.tab() -- leaves the name as it was
  local was = typing
  typing = nil
  return was
end

return P
