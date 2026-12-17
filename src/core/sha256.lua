-- SHA-256 en LuaJIT pur (FIPS 180-4), pour les tests hors jeu et en repli si ac.checksumSHA256 manque.
local bit = require('bit')
local ffi = require('ffi')

local band, bxor, bnot = bit.band, bit.bxor, bit.bnot
local rshift, ror, tobit, bswap = bit.rshift, bit.ror, bit.tobit, bit.bswap

local M = {}

-- stylua: ignore
local K = ffi.new('const int32_t[64]', {
  0x428a2f98, 0x71374491, -0x4a3f0431, -0x164a245b, 0x3956c25b, 0x59f111f1, -0x6dc07d5c, -0x54e3a12b,
  -0x27f85568, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, -0x7f214e02, -0x6423f959, -0x3e640e8c,
  -0x1b64963f, -0x1041b87a, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  -0x67c1aeae, -0x57ce3993, -0x4ffcd838, -0x40a68039, -0x391ff40d, -0x2a586eb9, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, -0x7e3d36d2, -0x6d8dd37b,
  -0x5d40175f, -0x57e599b5, -0x3db47490, -0x3893ae5d, -0x2e6d17e7, -0x2966f9dc, -0xbf1ca7b, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, -0x7b3787ec, -0x7338fdf8, -0x6f410006, -0x5baf9315, -0x41065c09, -0x398e870e,
})

local W = ffi.new('int32_t[64]')

local function compress(H, p)
  -- p : const int32_t* sur 16 mots big-endian
  for i = 0, 15 do
    W[i] = bswap(p[i])
  end
  for i = 16, 63 do
    local w15, w2 = W[i - 15], W[i - 2]
    local s0 = bxor(ror(w15, 7), ror(w15, 18), rshift(w15, 3))
    local s1 = bxor(ror(w2, 17), ror(w2, 19), rshift(w2, 10))
    W[i] = tobit(W[i - 16] + s0 + W[i - 7] + s1)
  end
  local a, b, c, d, e, f, g, h = H[0], H[1], H[2], H[3], H[4], H[5], H[6], H[7]
  for i = 0, 63 do
    local S1 = bxor(ror(e, 6), ror(e, 11), ror(e, 25))
    local ch = bxor(band(e, f), band(bnot(e), g))
    local t1 = tobit(h + S1 + ch + K[i] + W[i])
    local S0 = bxor(ror(a, 2), ror(a, 13), ror(a, 22))
    local maj = bxor(band(a, b), band(a, c), band(b, c))
    local t2 = tobit(S0 + maj)
    h, g, f, e, d, c, b, a = g, f, e, tobit(d + t1), c, b, a, tobit(t1 + t2)
  end
  H[0], H[1], H[2], H[3] = tobit(H[0] + a), tobit(H[1] + b), tobit(H[2] + c), tobit(H[3] + d)
  H[4], H[5], H[6], H[7] = tobit(H[4] + e), tobit(H[5] + f), tobit(H[6] + g), tobit(H[7] + h)
end

---Empreinte SHA-256 en hexadécimal minuscule.
---@param data string
---@return string
function M.hex(data)
  local H = ffi.new('int32_t[8]', {
    0x6a09e667,
    -0x4498517b,
    0x3c6ef372,
    -0x5ab00ac6,
    0x510e527f,
    -0x64fa9774,
    0x1f83d9ab,
    0x5be0cd19,
  })
  local len = #data
  local full = len - len % 64
  local src = ffi.cast('const uint8_t*', data)
  for off = 0, full - 1, 64 do
    compress(H, ffi.cast('const int32_t*', src + off))
  end
  -- Dernier(s) bloc(s) : reste + 0x80 + zéros + longueur en bits (64 bits big-endian).
  local tail = ffi.new('uint8_t[128]')
  local rem = len - full
  ffi.copy(tail, src + full, rem)
  tail[rem] = 0x80
  local blocks = (rem + 9 <= 64) and 1 or 2
  local bits = len * 8
  for i = 0, 7 do
    tail[blocks * 64 - 1 - i] = bits % 256
    bits = math.floor(bits / 256)
  end
  for b = 0, blocks - 1 do
    compress(H, ffi.cast('const int32_t*', tail + b * 64))
  end
  local out = {}
  for i = 0, 7 do
    out[i + 1] = bit.tohex(H[i], 8)
  end
  return table.concat(out)
end

return M
