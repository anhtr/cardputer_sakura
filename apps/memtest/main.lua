-- Memory Test
-- version: 0.1
-- category: hardware
-- network: https
-- Measures what Lua memory really costs on the device. For each kind of
-- object it compares what Lua counts (sys.memory) with the real drop in free
-- heap (sys.heap): the difference is the allocator's hidden cost per block.
-- Then it fills Lua memory almost to its limit and does one GET, to see what
-- the system has left at that point, and tries screen.buffered(true).
--
-- Settings > Memory report runs it at each network level (issue #11,
-- ADR 0020) and copies its rows into the report. It also runs on its own.
-- Rows go to memtest_<boot>.csv in its data folder:
--   start,<lua_used>,<lua_limit>,<heap_free>,<heap_largest>
--   kind,<name>,<count>,<lua_bytes>,<heap_bytes>,<extra_bytes_per_block>
--   fill,<lua_used>,<lua_limit>,<heap_free>,<heap_largest>
--   net,<url kind>,<result>,<heap_free>,<heap_largest>
--   buffered,<ok>,<heap_drop>
--   freed,<lua_used>,<heap_free>,<heap_largest>

local FILE = ("memtest_%05d.csv"):format(sys.boot or 0)
local URL_HTTPS = "https://github.com/anhtr/cardputer_sakura/releases/latest/download/version.txt"
local URL_HTTP = "http://example.com/"
local FILL_CHUNK = 2048       -- bytes per string while filling
local FILL_MARGIN = 12 * 1024 -- stop this far below the limit (room for the GET's body)
local EXIT_AFTER_MS = 5000    -- leave by itself when done (the report waits for it)

local shown = {}  -- lines on screen
local step = 1
local fill = {}
local done_at

local function kb(n) return ("%dK"):format(n // 1024) end

local function draw()
  screen.clear(screen.BLACK)
  screen.text(4, 4, "Memory test", screen.GREEN, 2)
  for i, s in ipairs(shown) do
    screen.text(4, 14 + i * 12, s, screen.WHITE, 1)
  end
  if done_at then
    screen.text(4, 124, "Done. Any key to leave", screen.DARKGREY, 1)
  end
end

local function show(s)
  shown[#shown + 1] = s
  if #shown > 8 then table.remove(shown, 1) end
  draw()
end

local function log(row) storage.append(FILE, row .. "\n") end

-- Collect garbage until nothing changes, then read both counters.
local function settle()
  collectgarbage("collect")
  collectgarbage("collect")
  local used = sys.memory()
  local free = sys.heap()
  return used, free
end

-- Makes n objects with make(i), keeps them, and compares the two counts.
local function measure(name, n, make)
  local u0, f0 = settle()
  local keep = {}
  for i = 1, n do keep[i] = make(i) end
  local u1, f1 = settle()
  local lua_b, heap_b = u1 - u0, f0 - f1
  local extra = (heap_b - lua_b) // n
  keep = nil
  log(("kind,%s,%d,%d,%d,%d"):format(name, n, lua_b, heap_b, extra))
  show(("%s x%d: lua %d heap %d (+%d/blk)"):format(name, n, lua_b, heap_b, extra))
end

local steps = {
  function() measure("table", 1000, function() return {} end) end,
  function() measure("table4", 500, function(i) return { x = i, y = 2, z = 3, w = 4 } end) end,
  function() measure("str24", 1000, function(i) return ("s%05d"):format(i) .. ("x"):rep(18) end) end,
  function() measure("closure", 500, function(i) return function() return i end end) end,
  function() measure("str8k", 6, function(i) return tostring(i):rep(8192) end) end,
  -- Fill Lua memory in small pieces, a few per frame (each call must stay short).
  function()
    local used, limit = sys.memory()
    for _ = 1, 8 do
      if used + FILL_CHUNK + FILL_MARGIN >= limit then
        local free, largest = sys.heap()
        log(("fill,%d,%d,%d,%d"):format(used, limit, free, largest))
        show(("full: lua %s/%s, heap free %s big %s"):format(kb(used), kb(limit), kb(free), kb(largest)))
        return true
      end
      local ok = pcall(function()
        fill[#fill + 1] = (#fill % 10 .. "."):rep(FILL_CHUNK // 2)
      end)
      if not ok then
        used = limit -- out of memory sooner than expected: stop here
      else
        used = sys.memory()
      end
    end
    return false -- not full yet: run this step again next frame
  end,
  -- One GET while Lua is full: whatever the system needs now comes from the
  -- reserve. HTTPS where declared, else plain HTTP.
  function()
    local kind, url = "https", URL_HTTPS
    local ok, body, status = pcall(net.get, URL_HTTPS, 2048)
    if ok and body == nil and status == "https not declared" then
      kind, url = "http", URL_HTTP
      ok, body, status = pcall(net.get, URL_HTTP, 2048)
    end
    local result
    if not ok then result = "error " .. tostring(body)
    elseif body then result = "status " .. tostring(status)
    else result = tostring(status) end
    result = result:gsub("[,\n]", ";")
    local free, largest = sys.heap()
    log(("net,%s,%s,%d,%d"):format(kind, result, free, largest))
    show(("%s: %s, heap %s"):format(kind, result, kb(free)))
  end,
  function()
    fill = {}
    local used, free = settle()
    local _, largest = sys.heap()
    log(("freed,%d,%d,%d"):format(used, free, largest))
    show(("freed: lua %s, heap %s big %s"):format(kb(used), kb(free), kb(largest)))
  end,
  function()
    local _, f0 = settle()
    local ok = screen.buffered(true)
    local _, f1 = settle()
    screen.buffered(false)
    log(("buffered,%s,%d"):format(tostring(ok), f0 - f1))
    show(("buffered: %s, %d bytes"):format(tostring(ok), f0 - f1))
  end,
}

function on_start()
  local used, limit = sys.memory()
  local free, largest = sys.heap()
  log(("start,%d,%d,%d,%d"):format(used, limit, free, largest))
  show(("limit %s, heap free %s big %s"):format(kb(limit), kb(free), kb(largest)))
end

function on_frame()
  if done_at then
    if sys.millis() - done_at >= EXIT_AFTER_MS then sys.exit() end
    return
  end
  if steps[step]() ~= false then step = step + 1 end
  if step > #steps then
    done_at = sys.millis()
    draw()
  end
end

function on_key()
  if done_at then sys.exit() end
end
