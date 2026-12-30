-- crypto.* for the build machine (tools/app_sim.lua, tests/data/meshcore_app.lua), as
-- docs/APP_API.md describes it. SHA-256, HMAC and AES are the real thing, written in Lua. The
-- signatures and the shared secret are not: they only fit together, so that the other side
-- of a pretend conversation can check them. Works with 32-bit and 64-bit integers.

local M = {}

local function rol(v, n) v = v & 0xffffffff; return (v << n | v >> (32 - n)) & 0xffffffff end

local function words(hex)
  local t = {}
  for w in hex:gmatch("%x+") do t[#t + 1] = string.unpack(">I4", (w:gsub("..", function(b) return string.char(tonumber(b, 16)) end))) end
  return t
end
local H = words("6a09e667 bb67ae85 3c6ef372 a54ff53a 510e527f 9b05688c 1f83d9ab 5be0cd19")
local K = words([[
  428a2f98 71374491 b5c0fbcf e9b5dba5 3956c25b 59f111f1 923f82a4 ab1c5ed5
  d807aa98 12835b01 243185be 550c7dc3 72be5d74 80deb1fe 9bdc06a7 c19bf174
  e49b69c1 efbe4786 0fc19dc6 240ca1cc 2de92c6f 4a7484aa 5cb0a9dc 76f988da
  983e5152 a831c66d b00327c8 bf597fc7 c6e00bf3 d5a79147 06ca6351 14292967
  27b70a85 2e1b2138 4d2c6dfc 53380d13 650a7354 766a0abb 81c2c92e 92722c85
  a2bfe8a1 a81a664b c24b8b70 c76c51a3 d192e819 d6990624 f40e3585 106aa070
  19a4c116 1e376c08 2748774c 34b0bcb5 391c0cb3 4ed8aa4a 5b9cca4f 682e6ff3
  748f82ee 78a5636f 84c87814 8cc70208 90befffa a4506ceb bef9a3f7 c67178f2
]])

function M.sha256(msg)
  local h = { table.unpack(H) }
  local len = #msg
  msg = msg .. "\128" .. ("\0"):rep(-(len + 9) % 64) .. "\0\0\0\0" .. string.pack(">I4", len * 8)
  local w = {}
  for at = 1, #msg, 64 do
    for i = 1, 16 do w[i] = string.unpack(">I4", msg, at + 4 * i - 4) end
    for i = 17, 64 do
      local a, b = w[i - 15] & 0xffffffff, w[i - 2] & 0xffffffff
      w[i] = w[i - 16] + (rol(a, 25) ~ rol(a, 14) ~ a >> 3) + w[i - 7] + (rol(b, 15) ~ rol(b, 13) ~ b >> 10) & 0xffffffff
    end
    local a, b, c, d, e, f, g, x = table.unpack(h)
    for i = 1, 64 do
      local t = x + (rol(e, 26) ~ rol(e, 21) ~ rol(e, 7)) + (e & f ~ ~e & g) + K[i] + w[i]
      local u = (rol(a, 30) ~ rol(a, 19) ~ rol(a, 10)) + (a & b ~ a & c ~ b & c)
      x, g, f, e, d, c, b, a = g, f, e, d + t & 0xffffffff, c, b, a, t + u & 0xffffffff
    end
    for i, v in ipairs { a, b, c, d, e, f, g, x } do h[i] = h[i] + v & 0xffffffff end
  end
  local out = {}
  for i = 1, 8 do out[i] = string.char(h[i] >> 24 & 255, h[i] >> 16 & 255, h[i] >> 8 & 255, h[i] & 255) end
  return table.concat(out)
end

local function xor(s, v) return (s:gsub(".", function(c) return string.char(c:byte() ~ v) end)) end

function M.hmac(key, msg)
  if #key > 64 then key = M.sha256(key) end
  key = key .. ("\0"):rep(64 - #key)
  return M.sha256(xor(key, 0x5c) .. M.sha256(xor(key, 0x36) .. msg))
end

local function times2(v) return (v << 1 ~ (v >> 7) * 0x1b) & 255 end
local function times(a, b)
  local r = 0
  while b > 0 do
    if b & 1 == 1 then r = r ~ a end
    a, b = times2(a), b >> 1
  end
  return r
end

local SBOX, UNBOX = {}, {}
do
  local p, q = 1, 1
  repeat -- p goes through all bytes, q is 1 / p
    p = p ~ times2(p)
    q = q ~ q << 1; q = q ~ q << 2; q = q ~ q << 4; q = q & 255
    if q & 128 ~= 0 then q = q ~ 9 end
    local function r8(n) return (q << n | q >> (8 - n)) & 255 end
    SBOX[p] = q ~ r8(1) ~ r8(2) ~ r8(3) ~ r8(4) ~ 0x63
  until p == 1
  SBOX[0] = 0x63
  for k, v in pairs(SBOX) do UNBOX[v] = k end
end

local function schedule(key)
  local w, rcon = { key:byte(1, 16) }, 1
  for i = 17, 176, 4 do
    local t = { w[i - 4], w[i - 3], w[i - 2], w[i - 1] }
    if i % 16 == 1 then
      t = { SBOX[t[2]] ~ rcon, SBOX[t[3]], SBOX[t[4]], SBOX[t[1]] }
      rcon = times2(rcon)
    end
    for k = 0, 3 do w[i + k] = w[i + k - 16] ~ t[k + 1] end
  end
  return w
end

local function mix(s, a, b, c, d)
  for col = 1, 13, 4 do
    local v = { s[col], s[col + 1], s[col + 2], s[col + 3] }
    for k = 0, 3 do
      s[col + k] = times(v[k + 1], a) ~ times(v[(k + 1) % 4 + 1], b) ~ times(v[(k + 2) % 4 + 1], c) ~ times(v[(k + 3) % 4 + 1], d)
    end
  end
end

function M.aes(key, data, decrypt)
  assert(#key == 16 and #data % 16 == 0, "bad argument to 'aes'")
  local w, out = schedule(key), {}
  local function add(s, round) for k = 1, 16 do s[k] = s[k] ~ w[round * 16 + k] end end
  local function sub(s, box, dir) -- the box, and the rows shifted
    local r = {}
    for k = 0, 15 do r[k + 1] = box[s[(k + dir * 4 * (k % 4)) % 16 + 1]] end
    return r
  end
  for at = 1, #data, 16 do
    local s = { data:byte(at, at + 15) }
    if decrypt then
      add(s, 10)
      for round = 9, 0, -1 do
        s = sub(s, UNBOX, -1)
        add(s, round)
        if round > 0 then mix(s, 14, 11, 13, 9) end
      end
    else
      add(s, 0)
      for round = 1, 10 do
        s = sub(s, SBOX, 1)
        if round < 10 then mix(s, 2, 3, 1, 1) end
        add(s, round)
      end
    end
    out[#out + 1] = string.char(table.unpack(s))
  end
  return table.concat(out)
end

-- Not Ed25519: a signature anyone could make.
function M.sign_as(pub, data) return M.sha256("s" .. pub .. data) .. M.sha256(pub .. data) end
function M.verify(pub, data, sig) return sig == M.sign_as(pub, data) end
function M.shared_by(a, b) return M.sha256(a < b and a .. b or b .. a) end

return M
