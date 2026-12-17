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

---Fichier .ai v7 sans grille à partir d'une liste de points { x, z, y? } ; extra : vitesse, bords, tangente.
---@param pts table[]
---@param o {speed:number?, side:number?, closed:boolean?}?
---@return string
function M.fromXZ(pts, o)
  o = o or {}
  local n = #pts
  local w = binio.writer()
  w:i32(7)
  w:i32(n)
  w:i32(0)
  w:i32(0)
  local acc = 0
  for i, p in ipairs(pts) do
    if i > 1 then
      local q = pts[i - 1]
      acc = acc + math.sqrt((p.x - q.x) ^ 2 + ((p.y or 0) - (q.y or 0)) ^ 2 + (p.z - q.z) ^ 2)
    end
    w:f32(p.x)
    w:f32(p.y or 0)
    w:f32(p.z)
    w:f32(acc)
    w:i32(i - 1)
  end
  w:i32(n)
  for i, p in ipairs(pts) do
    local nx = pts[i % n + 1]
    local tx, tz = nx.x - p.x, nx.z - p.z
    local l = math.sqrt(tx * tx + tz * tz)
    if l > 0 then
      tx, tz = tx / l, tz / l
    end
    local side = p.side or o.side or 5
    local v = { p.speed or o.speed or 40, 1, 0, 0, 0, side, side, 0, 1, 0, 1, 0, 2, tx, 0, tz, 0, 0 }
    for j = 1, 18 do
      w:f32(v[j])
    end
  end
  w:i32(0)
  return w:result()
end

---Document spline_io à partir de points.
function M.doc(pts, o)
  local doc = assert(require('src/core/spline_io').read(M.fromXZ(pts, o)))
  return doc
end

---Stade : deux lignes droites de longueur `straight` reliées par deux demi-cercles de rayon R, pas `step` (m).
---Sens trigonométrique dans le plan XZ, départ au milieu de la ligne droite basse.
---@return table[]
function M.stadium(straight, R, step)
  local pts = {}
  local function add(x, z)
    pts[#pts + 1] = { x = x, z = z }
  end
  local half = straight / 2
  local ns = math.max(1, math.floor(straight / step + 0.5))
  local na = math.max(2, math.floor(math.pi * R / step + 0.5))
  for i = 0, ns - 1 do
    add(-half + straight * i / ns + half, -R)
  end
  for i = 0, na - 1 do
    local a = -math.pi / 2 + math.pi * i / na
    add(straight + R * math.cos(a), R * math.sin(a))
  end
  for i = 0, ns - 1 do
    add(straight - straight * i / ns, R)
  end
  for i = 0, na - 1 do
    local a = math.pi / 2 + math.pi * i / na
    add(R * math.cos(a), R * math.sin(a))
  end
  return pts
end

return M
