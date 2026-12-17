-- Fabrique des fichiers .ai synthétiques (format v7) pour les tests.
local binio = require('src/core/binio')

local M = {}

---@class synth.Opts
---@field n integer?            -- points (défaut 120)
---@field radius number?        -- rayon du cercle (m, défaut 200)
---@field version integer?
---@field extraCount integer?
---@field grid 'none'|'nested'|'flat'|nil
---@field hasGrid integer?      -- force la valeur du drapeau
---@field nanAt integer?        -- point dont x vaut NaN
---@field trailing string?      -- octets ajoutés à la fin

---Fichier .ai : cercle de n points, champs extra plausibles.
---@param o synth.Opts?
---@return string
function M.ai(o)
  o = o or {}
  local n = o.n or 120
  local R = o.radius or 200
  local w = binio.writer()
  w:i32(o.version or 7)
  w:i32(n)
  w:i32(0)
  w:i32(0)
  local step = 2 * math.pi * R / n
  for i = 0, n - 1 do
    local a = 2 * math.pi * i / n
    w:f32((o.nanAt == i) and (0 / 0) or R * math.cos(a))
    w:f32(0)
    w:f32(R * math.sin(a))
    w:f32(i * step)
    w:i32(i)
  end
  w:i32(o.extraCount or n)
  for i = 0, n - 1 do
    local a = 2 * math.pi * i / n
    local v = { 40, 1, 0, 0, R, 5, 5, 0, -1, 0, 1, 0, step, -math.sin(a), 0, math.cos(a), 0, 0 }
    for j = 1, 18 do
      w:f32(v[j])
    end
  end
  local grid = o.grid or 'none'
  w:i32(o.hasGrid or (grid == 'none' and 0 or 1))
  if grid ~= 'none' then
    local nx, nz = 3, 2
    for _, v in ipairs({ R, 0, R, -R, 0, -R }) do
      w:f32(v)
    end
    w:i32(10)
    w:f32(10)
    w:i32(nx)
    if grid == 'flat' then
      w:i32(nz)
    end
    for x = 0, nx - 1 do
      if grid == 'nested' then
        w:i32(nz)
      end
      for z = 0, nz - 1 do
        local cnt = (x + z) % 3
        w:i32(cnt)
        for k = 0, cnt - 1 do
          w:i32((x * 7 + z * 3 + k) % n)
        end
      end
    end
  end
  if o.trailing then
    w:raw(o.trailing)
  end
  return w:result()
end

return M
