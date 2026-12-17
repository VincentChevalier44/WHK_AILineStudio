-- Lecture et écriture binaires little-endian, sans perte (LuaJIT ffi).
-- Les valeurs float32 ne passent jamais par un nombre Lua pour être réécrites : les blocs sont copiés
-- octet pour octet dans des tableaux ffi, ce qui préserve tous les motifs de bits (-0.0, NaN signalés…).
local ffi = require('ffi')

local M = {}

assert(ffi.abi('le'), 'binio : plateforme big-endian non prise en charge')

---@class binio.Reader
---@field data string     -- données source (gardées en vie tant que le lecteur existe)
---@field ptr ffi.cdata*  -- const uint8_t* sur data
---@field size integer
---@field pos integer     -- position courante, 0-based

local Reader = {}
Reader.__index = Reader

---Crée un lecteur sur une chaîne binaire.
---@param data string
---@return binio.Reader
function M.reader(data)
  assert(type(data) == 'string', 'binio.reader : chaîne attendue')
  return setmetatable({ data = data, ptr = ffi.cast('const uint8_t*', data), size = #data, pos = 0 }, Reader)
end

---Nombre d'octets restant à lire.
---@return integer
function Reader:remaining()
  return self.size - self.pos
end

---Vrai s'il reste au moins n octets.
---@param n integer
---@return boolean
function Reader:has(n)
  return n >= 0 and self.pos + n <= self.size
end

---Lit un int32 signé ; nil si les données sont épuisées.
---@return integer?
function Reader:i32()
  if not self:has(4) then
    return nil
  end
  local v = ffi.cast('const int32_t*', self.ptr + self.pos)[0]
  self.pos = self.pos + 4
  return tonumber(v)
end

---Lit un int32 à une position donnée sans déplacer le curseur ; nil hors limites.
---@param at integer
---@return integer?
function Reader:i32At(at)
  if at < 0 or at + 4 > self.size then
    return nil
  end
  return tonumber(ffi.cast('const int32_t*', self.ptr + at)[0])
end

---Lit un float32 (converti en nombre Lua, pour l'analyse seulement) ; nil si épuisé.
---@return number?
function Reader:f32()
  if not self:has(4) then
    return nil
  end
  local v = ffi.cast('const float*', self.ptr + self.pos)[0]
  self.pos = self.pos + 4
  return tonumber(v)
end

---Copie n octets dans un tableau ffi du type donné (ex. 'float[?]', 'ai_point[?]').
---Le nombre d'éléments est count ; n = count * sizeof(élément). Renvoie nil si épuisé.
---@param ctype string  type VLA ffi, ex. 'float[?]'
---@param count integer
---@param elemSize integer
---@return ffi.cdata*?
function Reader:block(ctype, count, elemSize)
  local n = count * elemSize
  if count < 0 or not self:has(n) then
    return nil
  end
  local arr = ffi.new(ctype, math.max(count, 1))
  if n > 0 then
    ffi.copy(arr, self.ptr + self.pos, n)
  end
  self.pos = self.pos + n
  return arr
end

---Renvoie les octets restants (ou n octets) sous forme de chaîne, sans les interpréter.
---@param n integer?
---@return string?
function Reader:raw(n)
  n = n or self:remaining()
  if not self:has(n) then
    return nil
  end
  local s = self.data:sub(self.pos + 1, self.pos + n)
  self.pos = self.pos + n
  return s
end

---@class binio.Writer
---@field parts string[]

local Writer = {}
Writer.__index = Writer

---Crée un écrivain (accumulation de morceaux, assemblés à la fin).
---@return binio.Writer
function M.writer()
  return setmetatable({ parts = {}, size = 0 }, Writer)
end

local i32buf = ffi.new('int32_t[1]')
local f32buf = ffi.new('float[1]')

---Écrit un int32 signé.
---@param v integer
function Writer:i32(v)
  i32buf[0] = v
  self:raw(ffi.string(i32buf, 4))
end

---Écrit un float32 à partir d'un nombre Lua (valeurs calculées, jamais des valeurs relues à préserver).
---@param v number
function Writer:f32(v)
  f32buf[0] = v
  self:raw(ffi.string(f32buf, 4))
end

---Écrit le contenu brut d'un tableau ffi (n octets).
---@param arr ffi.cdata*
---@param n integer
function Writer:block(arr, n)
  if n > 0 then
    self:raw(ffi.string(arr, n))
  end
end

---Écrit une chaîne telle quelle.
---@param s string
function Writer:raw(s)
  self.parts[#self.parts + 1] = s
  self.size = self.size + #s
end

---Assemble le résultat.
---@return string
function Writer:result()
  return table.concat(self.parts)
end

---Vrai si x est un nombre fini (ni NaN ni ±Inf).
---@param x number
---@return boolean
function M.isFinite(x)
  return x == x and x ~= math.huge and x ~= -math.huge
end

return M
