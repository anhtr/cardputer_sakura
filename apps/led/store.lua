-- The color and pattern on the SD card (state.txt). main.lua loads this only to read
-- (at the start) or save (true) them.

local NAME = "state.txt"

local function int(str, lo, hi)
  local n = math.tointeger(tonumber(str))
  return n and n >= lo and n <= hi and n or nil
end

local function three(str, a, b, c)
  local x, y, z = (str or ""):match("^(%d+),(%d+),(%d+)$")
  x, y, z = int(x, 0, a), int(y, 0, b), int(z, 0, c)
  if x and y and z then return { x, y, z } end
end

return function(save)
  if save then
    local function b(v) return v and 1 or 0 end
    return storage.write(NAME, table.concat({ "version=2",
      ("rgb=%d,%d,%d"):format(s.r, s.g, s.b), ("hsv=%d,%d,%d"):format(hsv[1], hsv[2], hsv[3]),
      "shape=" .. SHAPES[s.pat], ("round=%.0f"):format(s.round * 10), "low=" .. s.low, "msg=" .. s.msg,
      "dot=" .. s.dot, "kelvin=" .. s.kelvin, "balance=" .. b(s.bal), "curve=" .. b(s.curve), "beeps=" .. b(beeps) }, "\n") .. "\n")
  end
  -- Anything missing or out of range keeps its default.
  local f = {}
  for k, v in (storage.read(NAME) or ""):gmatch("(%w+)=([^\n]*)") do f[k] = v end
  local rgb, hsv_ = three(f.rgb, 255, 255, 255), three(f.hsv, 359, 100, 255)
  if rgb then
    -- A color from above the limit comes back under it, with the same hue.
    local most = math.max(rgb[1], rgb[2], rgb[3])
    if most > top() then for k = 1, 3 do rgb[k] = (rgb[k] * top() + most // 2) // most end end
    s.r, s.g, s.b = rgb[1], rgb[2], rgb[3]
    hsv[1], hsv[2], hsv[3] = rgbToHsv(s.r, s.g, s.b)
    if hsv_ then hsv[1], hsv[2] = hsv_[1], hsv_[2] end
  end
  for k, name in ipairs(SHAPES) do if f.shape == name then s.pat = k end end
  s.round = (int(f.round, 17, 200) or D.round * 10) / 10 -- 1.7 s suits every pattern
  s.low = int(f.low, 0, 100) or s.low
  s.dot = int(f.dot, 170, 500) or s.dot
  s.kelvin = int(f.kelvin, 2000, 10000) or 0
  if (f.msg or ""):find("^[A-Z0-9][A-Z0-9 ]*$") and #f.msg <= 12 then s.msg = f.msg end
  s.bal, s.curve, beeps = f.balance == "1", f.curve == "1", f.beeps ~= "0"
end
