-- Lecture et écriture des splines IA : ai/fast_lane.ai, ai/pit_lane.ai, data/ideal_line.ai (PDR §5.1, v1.1).
--
-- Format v7 confirmé (V-02, docs/verifications.md) :
--   int32 version (=7), int32 N, int32 lapTime, int32 sampleCount
--   N × { float32 x, y, z, length ; int32 id }                     -- 20 octets
--   int32 extraCount (=N) ; N × 18 float32                          -- 72 octets
--   int32 hasGrid ; si 1 : grille spatiale (deux variantes, voir validateGrid)
-- Tout est conservé à l'identique : points et données par point dans des tableaux ffi copiés octet pour octet,
-- grille gardée en octets bruts (jamais décodée en tables Lua), pour que écrire(lire(f)) == f.
local ffi = require('ffi')
local platform=require('src/core/platform')
local binio = require('src/core/binio')

local M = {}

-- Bornes de lecture (PDR §5.1).
M.VERSION = 7
M.MIN_POINTS = 50 -- points
M.MAX_POINTS = 200000 -- points
M.POINT_SIZE = 20 -- octets
M.EXTRA_SIZE = 72 -- octets (18 float32)
M.HEADER_SIZE = 16 -- octets
M.MAX_COORD = 1e6 -- m : aucun circuit ne s'étend à 1000 km de l'origine ; au-delà, fichier abîmé (E_RANGE)

if not pcall(ffi.typeof, 'whk_ai_point') then
  ffi.cdef([[
    typedef struct { float x, y, z, length; int32_t id; } whk_ai_point;
    typedef struct { float v[18]; } whk_ai_extra;
  ]])
end
assert(ffi.sizeof('whk_ai_point') == M.POINT_SIZE and ffi.sizeof('whk_ai_extra') == M.EXTRA_SIZE)

-- Index (0-based) des 18 champs du bloc extra. Rôles confirmés ou non : voir PDR §5.1 et V-03.
M.F = {
  speed = 0, -- m/s (confirmé)
  gas = 1,
  brake = 2,
  obsoleteLatG = 3,
  radius = 4, -- m (confirmé sur fast_lane)
  sideLeft = 5, -- m (confirmé)
  sideRight = 6, -- m (confirmé)
  camber = 7,
  direction = 8, -- ±1, rôle non confirmé : recopié
  normalX = 9,
  normalY = 10,
  normalZ = 11,
  length = 12, -- n'est PAS l'abscisse cumulée : recopié
  forwardX = 13,
  forwardY = 14,
  forwardZ = 15,
  tag = 16, -- toujours 0 observé : recopié
  grade = 17,
}

---@class spline.Error
---@field code string  -- E_TOO_SHORT, E_VERSION, E_COUNT, E_TRUNCATED, E_EXTRA_COUNT, E_NONFINITE, E_RANGE,
---                       E_GRID_FLAG, E_GRID
---@field message string
---@field offset integer?

local function err(code, message, offset)
  return nil, { code = code, message = message, offset = offset }
end

---@class spline.GridInfo
---@field variant 'nested'|'flat'
---@field k integer
---@field step number
---@field nx integer
---@field nz integer?        -- nz commun (variante plate) ou constant (imbriquée) ; nil si variable
---@field minX number
---@field minZ number
---@field maxX number
---@field maxZ number

---@class spline.Doc
---@field version integer
---@field n integer
---@field lapTime integer
---@field sampleCount integer
---@field points ffi.cdata*      -- whk_ai_point[n]
---@field extra ffi.cdata*       -- whk_ai_extra[n]
---@field hasGrid integer        -- 0 ou 1
---@field gridRaw string?        -- grille recalculée (octets après hasGrid) ; nil : celle du fichier source
---@field gridSrc string?        -- chaîne du fichier source (partagée, jamais copiée : évite de doubler la mémoire)
---@field gridOffset integer?    -- offset 0-based de la grille dans gridSrc
--- Règle : la grille n'est recalculée qu'à l'enregistrement (§14), jamais à chaque modification ; les commandes
--- d'annulation ne gardent jamais d'octets de grille. write() refuse une grille source devenue périmée.
---@field grid spline.GridInfo?

-- Parcourt les cellules à partir de l'offset o (0-based) ; renvoie le nouvel offset ou nil.
local function walkCells(r, o, count, n)
  local size = r.size
  for cell = 1, count do
    if cell%8192==0 then platform.yield() end
    local cnt = r:i32At(o)
    if not cnt or cnt < 0 or cnt > n then
      return nil
    end
    o = o + 4
    if o + 4 * cnt > size then
      return nil
    end
    local idx = ffi.cast('const int32_t*', r.ptr + o)
    for j = 0, cnt - 1 do
      local v = idx[j]
      if v < 0 or v >= n then
        return nil
      end
    end
    o = o + 4 * cnt
  end
  return o
end

---Valide la grille de fin (sans la décoder en tables) et renvoie sa description, ou nil.
---Variantes observées (V-02) :
---  imbriquée : int32 nx ; nx × { int32 nz ; nz × cellule }
---  plate     : int32 nx ; int32 nz ; nx·nz × cellule
---cellule = int32 count ; count × int32 index de point (dans [0, n)).
---L'en-tête ne permet pas de les distinguer : on retient celle qui se termine exactement à la fin.
---@param r binio.Reader
---@param start integer  offset 0-based du premier float de la grille (juste après hasGrid)
---@param n integer
---@return spline.GridInfo?
function M.validateGrid(r, start, n)
  if not r:has(0) or start < 0 or start % 4 ~= 0 or start + 40 > r.size then
    return nil
  end
  local fp = ffi.cast('const float*', r.ptr + start)
  for i=0,5 do
    if not binio.isFinite(fp[i]) then return nil end
  end
  local info = {
    maxX = tonumber(fp[0]),
    maxZ = tonumber(fp[2]),
    minX = tonumber(fp[3]),
    minZ = tonumber(fp[5]),
    k = r:i32At(start + 24),
    step = tonumber(ffi.cast('const float*', r.ptr + start + 28)[0]),
    nx = r:i32At(start + 32),
  }
  local nx = info.nx
  if not nx or nx < 1 or nx > 1e6 or not info.k or info.k < 1 or info.k > n
      or not binio.isFinite(info.step) or info.step <= 0
      or info.maxX <= info.minX or info.maxZ <= info.minZ then
    return nil
  end
  -- Variante imbriquée.
  local o, ok, nzCommon = start + 36, true, nil
  local since = o
  for x = 1, nx do
    local nz = r:i32At(o)
    if not nz or nz < 1 then
      ok = false
      break
    end
    if x == 1 then
      nzCommon = nz
    elseif nz ~= nzCommon then
      nzCommon = nil
    end
    if o-since >= 65536 then platform.yield(); since=o end
    o = walkCells(r, o + 4, nz, n)
    if not o then
      ok = false
      break
    end
  end
  if ok and o == r.size then
    info.variant, info.nz = 'nested', nzCommon
    return info
  end
  -- Variante plate.
  local nz = r:i32At(start + 36)
  if nz and nz > 0 and nx * nz <= 1e8 then
    o = walkCells(r, start + 40, nx * nz, n)
    if o == r.size then
      info.variant, info.nz = 'flat', nz
      return info
    end
  end
  return nil
end

---Lit une spline IA. Ne lève jamais d'erreur : renvoie doc ou nil, erreur typée.
---@param data string
---@return spline.Doc?, spline.Error?
function M.read(data)
  if type(data) ~= 'string' then
    return err('E_TOO_SHORT', 'données absentes', 0)
  end
  local r = binio.reader(data)
  if r.size < M.HEADER_SIZE then
    return err('E_TOO_SHORT', ('fichier trop court (%d octets)'):format(r.size), 0)
  end
  local version, n, lapTime, sampleCount = r:i32(), r:i32(), r:i32(), r:i32()
  if version ~= M.VERSION then
    return err('E_VERSION', ('version %d non prise en charge (attendu %d)'):format(version, M.VERSION), 0)
  end
  if n < M.MIN_POINTS or n > M.MAX_POINTS then
    return err('E_COUNT', ('nombre de points %d hors bornes [%d, %d]'):format(n, M.MIN_POINTS, M.MAX_POINTS), 4)
  end
  local points = r:block('whk_ai_point[?]', n, M.POINT_SIZE)
  if not points then
    return err('E_TRUNCATED', 'fichier tronqué dans le bloc des points', r.pos)
  end
  local extraCount = r:i32()
  if not extraCount then
    return err('E_TRUNCATED', 'fichier tronqué avant le bloc extra', r.pos)
  end
  if extraCount ~= n then
    return err('E_EXTRA_COUNT', ('bloc extra de %d entrées pour %d points'):format(extraCount, n), r.pos - 4)
  end
  local extra = r:block('whk_ai_extra[?]', n, M.EXTRA_SIZE)
  if not extra then
    return err('E_TRUNCATED', 'fichier tronqué dans le bloc extra', r.pos)
  end
  local isFinite = binio.isFinite
  for i = 0, n - 1 do
    if i%2048==0 then platform.yield() end
    local p = points[i]
    if not (isFinite(p.x) and isFinite(p.y) and isFinite(p.z) and isFinite(p.length)) then
      return err('E_NONFINITE', ('point %d : coordonnée non finie'):format(i), M.HEADER_SIZE + i * M.POINT_SIZE)
    end
    local lim = M.MAX_COORD
    if not (p.x >= -lim and p.x <= lim and p.y >= -lim and p.y <= lim and p.z >= -lim and p.z <= lim) then
      return err('E_RANGE', ('point %d : coordonnée à plus de 1000 km'):format(i), M.HEADER_SIZE + i * M.POINT_SIZE)
    end
    local v = extra[i].v
    for j = 0, 17 do
      if not isFinite(v[j]) then
        return err('E_NONFINITE', ('point %d : champ extra %d non fini'):format(i, j))
      end
    end
  end
  local hasGrid = r:i32()
  if hasGrid == nil then
    return err('E_TRUNCATED', 'fichier tronqué avant le drapeau de grille', r.pos)
  end
  local doc = {
    version = version,
    n = n,
    lapTime = lapTime,
    sampleCount = sampleCount,
    points = points,
    extra = extra,
    hasGrid = hasGrid,
  }
  if hasGrid == 0 then
    if r:remaining() ~= 0 then
      return err('E_GRID', ('%d octets inattendus après hasGrid = 0'):format(r:remaining()), r.pos)
    end
  elseif hasGrid == 1 then
    local grid = M.validateGrid(r, r.pos, n)
    if not grid then
      return err('E_GRID', 'grille de fin illisible (aucune variante connue ne se termine à la fin du fichier)', r.pos)
    end
    doc.grid = grid
    doc.gridSrc, doc.gridOffset = data, r.pos
  else
    return err('E_GRID_FLAG', ('drapeau de grille %d inconnu'):format(hasGrid), r.pos - 4)
  end
  return doc
end

-- Contournement d'un défaut du compilateur LuaJIT (constaté avec LuaJIT 2.1, GC64) : une trace qui part de la fin
-- de read et enchaîne sur l'appel suivant (nouvelles allocations ffi) fait planter le processus quand le
-- ramasse-miettes passe, avec les optimisations fwd / cse actives. read reste interprétée ; les fonctions qu'elle
-- appelle gardent le JIT. Coût mesuré : Nordschleife 0,02 → 0,04 s, Isle of Man 0,19 → 0,26 s.
-- Cas reproduit : tests/test_jit_read.lua.
if rawget(_G, 'jit') and jit.off then
  jit.off(M.read)
end

-- Variantes historiques observées dans data/ideal_line.ai. Seules les coordonnées
-- servent à créer un brouillon. Une v2, v3 ou v6 ne doit jamais passer pour une v7.
function M.idealStride(version)
  if version == 2 then return 28 end
  if version == 3 or version == 6 then return 64 end
end

function M.readIdeal(data)
  if type(data) ~= 'string' or #data < 12 then return M.read(data) end
  local r = binio.reader(data)
  local version, n = r:i32(), r:i32()
  local stride = M.idealStride(version)
  if not stride then return M.read(data) end
  if n < M.MIN_POINTS or n > M.MAX_POINTS then return err('E_COUNT', 'nombre de points invalide', 4) end
  local bytes = 12 + n * stride
  if #data ~= bytes then
    return err(#data < bytes and 'E_TRUNCATED' or 'E_VERSION', 'taille de ligne idéale incompatible')
  end
  local points = ffi.new('whk_ai_point[?]', n)
  local isFinite = binio.isFinite
  for i = 0, n - 1 do
    if i % 2048 == 0 then platform.yield() end
    r.pos = 12 + i * stride
    local x, y, z = r:f32(), r:f32(), r:f32()
    if not isFinite(x) or not isFinite(y) or not isFinite(z) then
      return err('E_NONFINITE', 'coordonnée de ligne idéale invalide', r.pos - 12)
    end
    if math.max(math.abs(x), math.abs(y), math.abs(z)) > M.MAX_COORD then
      return err('E_RANGE', 'coordonnée de ligne idéale hors limites', r.pos - 12)
    end
    local p = points[i]
    p.x, p.y, p.z, p.id = x, y, z, i
  end
  return { legacy = true, version = version, n = n, points = points }
end

---Sérialise une spline. Pour un document relu sans modification, le résultat est identique au fichier.
---@param doc spline.Doc
---@return string
function M.write(doc)
  if doc.legacy then return err('E_VERSION', 'ligne idéale ancienne en lecture seule') end
  local n = doc.n
  if doc.hasGrid == 1 and not doc.gridRaw and not M.gridStillValid(doc) then
    -- La grille du fichier source indexe des points qui ont bougé ou disparu : jamais écrite telle quelle.
    return err('E_GRID_STALE', 'grille de fin périmée : à recalculer avant écriture')
  end
  if doc.hasGrid == 1 and doc.gridRaw then
    -- Une grille recalculée ne vaut que pour les points sur lesquels elle a été calculée (M.setGrid).
    local snap = doc.gridRawPoints
    if type(snap) ~= 'string' or #snap ~= n * M.POINT_SIZE or not binio.memeq(snap, doc.points, #snap) then
      return err('E_GRID_STALE', 'grille recalculée périmée : les points ont changé depuis son calcul')
    end
  end
  local w = binio.writer()
  w:i32(doc.version)
  w:i32(n)
  w:i32(doc.lapTime)
  w:i32(doc.sampleCount)
  w:block(doc.points, n * M.POINT_SIZE)
  w:i32(n)
  w:block(doc.extra, n * M.EXTRA_SIZE)
  w:i32(doc.hasGrid)
  if doc.hasGrid == 1 then
    w:raw(M.gridBytes(doc))
  end
  return w:result()
end

---La grille du fichier source correspond-elle encore aux points (même nombre, mêmes octets) ?
---@param doc spline.Doc
---@return boolean
function M.gridStillValid(doc)
  if not doc.gridSrc then
    return false
  end
  local n = doc.n
  local srcN = binio.reader(doc.gridSrc):i32At(4)
  if srcN ~= n or #doc.gridSrc < M.HEADER_SIZE + n * M.POINT_SIZE then
    return false
  end
  local src = ffi.cast('const uint8_t*', doc.gridSrc) + M.HEADER_SIZE
  return binio.memeq(src, doc.points, n * M.POINT_SIZE)
end

---Octets de la grille (après hasGrid) : la grille recalculée si elle existe, sinon celle du fichier source.
---@param doc spline.Doc
---@return string
function M.gridBytes(doc)
  if doc.hasGrid ~= 1 then
    return ''
  end
  if doc.gridRaw then
    return doc.gridRaw
  end
  return doc.gridSrc:sub(doc.gridOffset + 1)
end

function M.clearGrid(doc)
  doc.hasGrid,doc.grid,doc.gridSrc,doc.gridOffset,doc.gridRaw,doc.gridRawPoints=0,nil,nil,nil,nil,nil
end

---Pose une grille recalculée (octets après hasGrid) et retient les points sur lesquels elle vaut : write refuse
---de l'écrire si les points changent ensuite.
---@param doc spline.Doc
---@param raw string
function M.setGrid(doc, raw)
  doc.hasGrid, doc.gridRaw = 1, raw
  doc.gridRawPoints = ffi.string(doc.points, doc.n * M.POINT_SIZE)
end

---Copie profonde d'un document (tableaux ffi dupliqués ; la grille brute, immuable, est partagée).
---@param doc spline.Doc
---@return spline.Doc
function M.clone(doc)
  local n = doc.n
  local points = ffi.new('whk_ai_point[?]', math.max(n, 1))
  local extra = ffi.new('whk_ai_extra[?]', math.max(n, 1))
  ffi.copy(points, doc.points, n * M.POINT_SIZE)
  ffi.copy(extra, doc.extra, n * M.EXTRA_SIZE)
  local c = {}
  for k, v in pairs(doc) do
    c[k] = v
  end
  c.points, c.extra = points, extra
  return c
end

return M
