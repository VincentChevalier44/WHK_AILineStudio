-- Géométrie d'une spline IA : abscisse curviligne, tangentes, normales, courbure, projection, virages.
-- Indices 0-based (comme les tableaux ffi du document). Plan horizontal = XZ (Y vertical, V-03 : normal.y ≈ 1).
--
-- Côté gauche : la normale gauche vaut SIDE_SIGN × (−tz, tx) pour une tangente (tx, tz).
-- SIDE_SIGN = −1 est établi hors jeu sur les fixtures (tests/test_geometry.lua) : à la corde, une ligne de course
-- frôle le bord intérieur, donc sideLeft < sideRight dans les virages à gauche. Avec −1, c'est vrai pour 125 cordes
-- sur 138 (9 circuits) ; avec +1, pour 13. Confirmation en jeu par l'Auto-test (T-06b) : point + normale × sideLeft
-- doit tomber sur ac.trackCoordinateToWorld(vec3(−1, 0, p)). Si T-06b donne l'inverse, setSideSign(1) est appliqué.
local ffi = require('ffi')

local M = {}

-- Seuils de détection des virages.
M.TURN_SMOOTH_M = 20 -- m, demi-fenêtre de lissage de la courbure
M.TURN_K_MIN = 1 / 400 -- 1/m, courbure minimale d'un virage (rayon 400 m)
M.TURN_MIN_ANGLE = math.rad(15) -- rad, variation de cap minimale d'un virage
M.TURN_MERGE_M = 30 -- m, deux virages de même sens plus proches sont fusionnés
M.GRID_CELL_M = 25 -- m, maille de l'index spatial des projections
M.GRID_SEG_CELLS_MAX = 1024 -- cellules : au-delà, le segment va dans la liste des longs segments (point aberrant)
M.GRID_COORD_MAX = 1e9 -- cellules : au-delà, plus d'indexation (flottants trop grands pour un pas de 1)
M.GRID_RINGS_MAX = 400 -- anneaux de recherche autour du point projeté

M.SIDE_SIGN = -1
M.sideConfirmedInGame = false -- passe à vrai après T-06b

---Règle le signe du côté gauche (résultat de l'étalonnage en jeu, T-06b).
---@param sign integer  -- 1 ou -1
function M.setSideSign(sign)
  assert(sign == 1 or sign == -1, 'geometry.setSideSign : 1 ou -1')
  M.SIDE_SIGN = sign
  M.sideConfirmedInGame = true
end

---@class geometry.Line
---@field doc table          -- document spline_io
---@field n integer
---@field closed boolean     -- boucle (fast_lane) ou ouverte (pit_lane)
---@field s ffi.cdata*       -- double[n+1] : abscisse 3D cumulée ; s[n] = longueur totale (boucle comprise si fermée)
---@field total number
local Line = {}
Line.__index = Line

---Crée la vue géométrique d'un document (recalculer avec :update() après modification des points).
---@param doc table
---@param closed boolean
---@return geometry.Line
function M.line(doc, closed)
  local L = setmetatable({ doc = doc, closed = closed and true or false }, Line)
  L:update()
  return L
end

---Recalcule l'abscisse cumulée et invalide les index.
function Line:update()
  local n = self.doc.n
  self.n = n
  self.s = ffi.new('double[?]', n + 1)
  local p = self.doc.points
  local acc = 0
  self.s[0] = 0
  for i = 1, n - 1 do
    local dx, dy, dz = p[i].x - p[i - 1].x, p[i].y - p[i - 1].y, p[i].z - p[i - 1].z
    acc = acc + math.sqrt(dx * dx + dy * dy + dz * dz)
    self.s[i] = acc
  end
  if self.closed and n > 1 then
    local dx, dy, dz = p[0].x - p[n - 1].x, p[0].y - p[n - 1].y, p[0].z - p[n - 1].z
    acc = acc + math.sqrt(dx * dx + dy * dy + dz * dz)
  end
  self.s[n] = acc
  self.total = acc
  self.grid = nil
  self.kCache = nil
end

---Indice ramené dans [0, n) pour une boucle, borné pour une ligne ouverte.
---@param i integer
---@return integer
function Line:wrap(i)
  local n = self.n
  if self.closed then
    return i % n
  end
  return math.max(0, math.min(n - 1, i))
end

---@param i integer
---@return number x, number y, number z
function Line:pos(i)
  local p = self.doc.points[self:wrap(i)]
  return p.x, p.y, p.z
end

---Distance 3D entre deux points.
---@return number
function Line:dist(i, j)
  local a, b = self.doc.points[self:wrap(i)], self.doc.points[self:wrap(j)]
  local dx, dy, dz = b.x - a.x, b.y - a.y, b.z - a.z
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

---Longueur du segment i → i+1 (0 en bout de ligne ouverte).
---@return number
function Line:segLen(i)
  if not self.closed and i >= self.n - 1 then
    return 0
  end
  return self:dist(i, i + 1)
end

---Tangente unitaire horizontale (différence centrée ; décentrée aux extrémités d'une ligne ouverte).
---@return number tx, number tz
function Line:tangent(i)
  local a, b = i - 1, i + 1
  if not self.closed then
    a, b = math.max(0, a), math.min(self.n - 1, b)
  end
  local ax, _, az = self:pos(a)
  local bx, _, bz = self:pos(b)
  local tx, tz = bx - ax, bz - az
  local l = math.sqrt(tx * tx + tz * tz)
  if l < 1e-9 then
    return 1, 0
  end
  return tx / l, tz / l
end

---Normale gauche horizontale (voir SIDE_SIGN).
---@return number nx, number nz
function Line:leftNormal(i)
  local tx, tz = self:tangent(i)
  return M.SIDE_SIGN * -tz, M.SIDE_SIGN * tx
end

---Variation de cap au point i (rad, signée, positive vers la gauche selon SIDE_SIGN), entre i−1→i et i→i+1.
---@return number
function Line:headingChange(i)
  if not self.closed and (i <= 0 or i >= self.n - 1) then
    return 0
  end
  local ax, _, az = self:pos(i - 1)
  local bx, _, bz = self:pos(i)
  local cx, _, cz = self:pos(i + 1)
  local ux, uz, vx, vz = bx - ax, bz - az, cx - bx, cz - bz
  local cross = ux * vz - uz * vx
  local dot = ux * vx + uz * vz
  if cross == 0 and dot == 0 then
    return 0
  end
  return M.SIDE_SIGN * math.atan2(cross, dot)
end

---Courbure signée (1/m) du cercle passant par i−1, i, i+1 dans le plan XZ.
---@return number
function Line:curvature(i)
  if not self.closed and (i <= 0 or i >= self.n - 1) then
    return 0
  end
  local ax, _, az = self:pos(i - 1)
  local bx, _, bz = self:pos(i)
  local cx, _, cz = self:pos(i + 1)
  local abx, abz, bcx, bcz, acx, acz = bx - ax, bz - az, cx - bx, cz - bz, cx - ax, cz - az
  local a = math.sqrt(abx * abx + abz * abz)
  local b = math.sqrt(bcx * bcx + bcz * bcz)
  local c = math.sqrt(acx * acx + acz * acz)
  local d = a * b * c
  if d < 1e-12 then
    return 0
  end
  return M.SIDE_SIGN * 2 * (abx * bcz - abz * bcx) / d
end

---Tableau des courbures (mis en cache jusqu'au prochain :update()).
---@return ffi.cdata*  -- double[n]
function Line:curvatures()
  if not self.kCache then
    local k = ffi.new('double[?]', self.n)
    for i = 0, self.n - 1 do
      k[i] = self:curvature(i)
    end
    self.kCache = k
  end
  return self.kCache
end

---Abscisse ramenée dans [0, total) pour une boucle, bornée sinon.
---@param s number
---@return number
function Line:wrapS(s)
  if self.closed then
    return s % self.total
  end
  return math.max(0, math.min(self.s[self.n - 1], s))
end

---Distance le long de la ligne de s1 vers s2, dans le sens de marche (boucle : toujours ≥ 0).
---@return number
function Line:forward(s1, s2)
  if self.closed then
    return (s2 - s1) % self.total
  end
  return s2 - s1
end

---Segment contenant l'abscisse s : indice i et fraction t dans [0, 1] vers i+1.
---@param s number
---@return integer i, number t
function Line:locate(s)
  s = self:wrapS(s)
  local lo, hi = 0, self.closed and self.n or self.n - 1
  -- Recherche dichotomique : s[lo] ≤ s < s[hi].
  while hi - lo > 1 do
    local mid = math.floor((lo + hi) / 2)
    if self.s[mid] <= s then
      lo = mid
    else
      hi = mid
    end
  end
  local len = self.s[lo + 1] - self.s[lo]
  local t = len > 0 and (s - self.s[lo]) / len or 0
  return lo, math.max(0, math.min(1, t))
end

---Point interpolé à l'abscisse s.
---@return number x, number y, number z
function Line:pointAt(s)
  local i, t = self:locate(s)
  local ax, ay, az = self:pos(i)
  local bx, by, bz = self:pos(i + 1)
  return ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t
end

---Valeur interpolée d'un champ du bloc extra à l'abscisse s.
---@param field integer  -- index spline_io.F
---@return number
function Line:extraAt(s, field)
  local i, t = self:locate(s)
  local e = self.doc.extra
  local a, b = e[self:wrap(i)].v[field], e[self:wrap(i + 1)].v[field]
  return a + (b - a) * t
end

---Indices des points dont l'abscisse est dans [s1, s2] (sens de marche, boucle gérée).
---@return integer[]
function Line:indicesBetween(s1, s2)
  local out = {}
  if self.closed then
    local span = (s2 - s1) % self.total
    local i0 = self:locate(s1)
    for j = 0, self.n - 1 do
      local i = (i0 + j) % self.n
      local d = (self.s[i] - s1) % self.total
      if d <= span + 1e-9 then
        out[#out + 1] = i
      elseif j > 0 then
        break
      end
    end
  else
    for i = 0, self.n - 1 do
      if self.s[i] >= s1 and self.s[i] <= s2 then
        out[#out + 1] = i
      end
    end
  end
  return out
end

-- Index spatial des segments (grille uniforme XZ) pour les projections répétées. Un segment qui couvrirait trop de
-- cellules (point aberrant d'un .ai abîmé, à des km ou à 1e30 m) n'est pas indexé : il va dans L.long, toujours
-- parcourue. Sans cela, coût et mémoire croissent comme le carré de la distance, et au-delà de 2e17 m le
-- compteur de boucle cesse d'avancer (x + 1 == x).
local function buildGrid(L)
  local cell = M.GRID_CELL_M
  local g, long = {}, {}
  local gx0, gx1, gz0, gz1 = math.huge, -math.huge, math.huge, -math.huge
  local segs = L.closed and L.n or L.n - 1
  for i = 0, segs - 1 do
    local ax, _, az = L:pos(i)
    local bx, _, bz = L:pos(i + 1)
    local x0, x1 = math.floor(math.min(ax, bx) / cell), math.floor(math.max(ax, bx) / cell)
    local z0, z1 = math.floor(math.min(az, bz) / cell), math.floor(math.max(az, bz) / cell)
    local lim = M.GRID_COORD_MAX
    if
      not (x0 >= -lim and x1 <= lim and z0 >= -lim and z1 <= lim)
      or (x1 - x0 + 1) * (z1 - z0 + 1) > M.GRID_SEG_CELLS_MAX
    then
      long[#long + 1] = i
    else
      gx0, gx1 = math.min(gx0, x0), math.max(gx1, x1)
      gz0, gz1 = math.min(gz0, z0), math.max(gz1, z1)
      for gx = x0, x1 do
        for gz = z0, z1 do
          local key = gx * 1000003 + gz
          local list = g[key]
          if not list then
            list = {}
            g[key] = list
          end
          list[#list + 1] = i
        end
      end
    end
  end
  L.grid, L.long = g, long
  L.gridBox = { gx0, gx1, gz0, gz1 }
end

local function projectOnSeg(L, i, x, z)
  local ax, _, az = L:pos(i)
  local bx, _, bz = L:pos(i + 1)
  local ux, uz = bx - ax, bz - az
  local l2 = ux * ux + uz * uz
  local t = l2 > 0 and ((x - ax) * ux + (z - az) * uz) / l2 or 0
  t = math.max(0, math.min(1, t))
  local px, pz = ax + ux * t, az + uz * t
  local dx, dz = x - px, z - pz
  return t, dx * dx + dz * dz
end

---@class geometry.Projection
---@field i integer      -- segment
---@field t number       -- fraction sur le segment
---@field s number       -- abscisse du point projeté
---@field dist number    -- distance horizontale
---@field lateral number -- décalage signé (+ = côté gauche selon SIDE_SIGN)

---Projection horizontale du point (x, z) sur la ligne (plus proche segment).
---@param x number
---@param z number
---@return geometry.Projection
function Line:project(x, z)
  if not self.grid then
    buildGrid(self)
  end
  local cell = M.GRID_CELL_M
  local gx, gz = math.floor(x / cell), math.floor(z / cell)
  local best, bestT, bestD = nil, 0, math.huge
  for _, i in ipairs(self.long) do
    local t, d2 = projectOnSeg(self, i, x, z)
    if d2 < bestD then
      best, bestT, bestD = i, t, d2
    end
  end
  local box = self.gridBox
  local function visit(ix, iz)
    local list = self.grid[ix * 1000003 + iz]
    if list then
      for _, i in ipairs(list) do
        local t, d2 = projectOnSeg(self, i, x, z)
        if d2 < bestD then
          best, bestT, bestD = i, t, d2
        end
      end
    end
  end
  -- Recherche en anneaux croissants (bords seulement, limités à l'emprise de la grille) ; on s'arrête quand
  -- l'anneau ne peut plus contenir mieux. Point loin de l'emprise : recherche exhaustive plus bas.
  local lim = M.GRID_COORD_MAX
  local near = gx >= box[1] - M.GRID_RINGS_MAX
    and gx <= box[2] + M.GRID_RINGS_MAX
    and gz >= box[3] - M.GRID_RINGS_MAX
    and gz <= box[4] + M.GRID_RINGS_MAX
    and math.abs(gx) <= lim
    and math.abs(gz) <= lim
  local found = false
  if near then
    for r = 0, M.GRID_RINGS_MAX do
      local xa, xb = math.max(gx - r, box[1]), math.min(gx + r, box[2])
      local za, zb = math.max(gz - r, box[3]), math.min(gz + r, box[4])
      if gz - r >= box[3] then
        for ix = xa, xb do
          visit(ix, gz - r)
        end
      end
      if r > 0 and gz + r <= box[4] then
        for ix = xa, xb do
          visit(ix, gz + r)
        end
      end
      if gx - r >= box[1] then
        for iz = math.max(za, gz - r + 1), math.min(zb, gz + r - 1) do
          visit(gx - r, iz)
        end
      end
      if r > 0 and gx + r <= box[2] then
        for iz = math.max(za, gz - r + 1), math.min(zb, gz + r - 1) do
          visit(gx + r, iz)
        end
      end
      if best and math.sqrt(bestD) <= r * cell then
        found = true
        break
      end
      if gx - r <= box[1] and gx + r >= box[2] and gz - r <= box[3] and gz + r >= box[4] then
        -- Toute l'emprise est parcourue : le meilleur trouvé est le bon.
        found = best ~= nil
        break
      end
    end
  end
  if not found then
    best, bestT, bestD = nil, 0, math.huge
  end
  if not best then
    -- Hors de portée de la grille : recherche exhaustive.
    local segs = self.closed and self.n or self.n - 1
    for i = 0, segs - 1 do
      local t, d2 = projectOnSeg(self, i, x, z)
      if d2 < bestD then
        best, bestT, bestD = i, t, d2
      end
    end
  end
  local ax, _, az = self:pos(best)
  local bx, _, bz = self:pos(best + 1)
  local ux, uz = bx - ax, bz - az
  local px, pz = ax + ux * bestT, az + uz * bestT
  local cross = ux * (z - pz) - uz * (x - px)
  local side = cross >= 0 and 1 or -1
  local s = self.s[best] + (self.s[best + 1] - self.s[best]) * bestT
  return { i = best, t = bestT, s = s, dist = math.sqrt(bestD), lateral = M.SIDE_SIGN * side * math.sqrt(bestD) }
end

---@class geometry.Turn
---@field index integer   -- numéro 1…n dans le sens de marche depuis le point 0
---@field name string     -- 'V1'…
---@field apex integer    -- indice du point de courbure maximale
---@field sStart number
---@field sApex number
---@field sEnd number
---@field dir integer     -- 1 gauche, −1 droite (selon SIDE_SIGN)
---@field angle number    -- variation de cap totale (rad, valeur absolue)
---@field radius number   -- rayon minimal (m)

---Détection des virages par maxima de courbure lissée (PDR §8 : « V1…Vn »).
---@return geometry.Turn[]
function Line:turns()
  local n = self.n
  local k = self:curvatures()
  -- Courbure lissée par moyenne glissante sur ±TURN_SMOOTH_M (fenêtre en points, pas moyen).
  local step = self.total / math.max(1, self.closed and n or n - 1)
  local w = math.max(1, math.floor(M.TURN_SMOOTH_M / math.max(step, 0.1)))
  local ks = ffi.new('double[?]', n)
  local acc, cnt = 0, 0
  for j = -w, w do
    if self.closed or (j >= 0 and j < n) then
      acc = acc + k[self:wrap(j)]
      cnt = cnt + 1
    end
  end
  for i = 0, n - 1 do
    ks[i] = acc / cnt
    local outI, inI = i - w, i + w + 1
    if self.closed then
      acc = acc - k[self:wrap(outI)] + k[self:wrap(inI)]
    else
      if outI >= 0 then
        acc = acc - k[outI]
        cnt = cnt - 1
      end
      if inI < n then
        acc = acc + k[inI]
        cnt = cnt + 1
      end
    end
  end
  -- Départ du balayage dans une ligne droite, pour ne pas couper un virage en deux sur une boucle.
  local start = 0
  if self.closed then
    for i = 0, n - 1 do
      if math.abs(ks[i]) < M.TURN_K_MIN then
        start = i
        break
      end
    end
  end
  local raw = {}
  local cur
  local last = self.closed and n or n
  for j = 0, last - 1 do
    local i = self:wrap(start + j)
    local v = ks[i]
    local dir = v > 0 and 1 or -1
    if math.abs(v) >= M.TURN_K_MIN then
      if cur and cur.dir == dir then
        cur.last = i
        cur.angle = cur.angle + math.abs(self:headingChange(i))
        if math.abs(v) > cur.kmax then
          cur.kmax, cur.apex = math.abs(v), i
        end
      else
        cur = { first = i, last = i, dir = dir, kmax = math.abs(v), apex = i, angle = math.abs(self:headingChange(i)) }
        raw[#raw + 1] = cur
      end
    else
      cur = nil
    end
  end
  -- Fusion des virages de même sens trop proches.
  local merged = {}
  for _, r in ipairs(raw) do
    local prev = merged[#merged]
    if prev and prev.dir == r.dir and self:forward(self.s[prev.last], self.s[r.first]) < M.TURN_MERGE_M then
      prev.last = r.last
      prev.angle = prev.angle + r.angle
      if r.kmax > prev.kmax then
        prev.kmax, prev.apex = r.kmax, r.apex
      end
    else
      merged[#merged + 1] = r
    end
  end
  local out = {}
  for _, r in ipairs(merged) do
    if r.angle >= M.TURN_MIN_ANGLE then
      out[#out + 1] = {
        apex = r.apex,
        sStart = self.s[r.first],
        sApex = self.s[r.apex],
        sEnd = self.s[r.last],
        dir = r.dir,
        angle = r.angle,
        radius = 1 / r.kmax,
      }
    end
  end
  table.sort(out, function(a, b)
    return a.sApex < b.sApex
  end)
  for i, t in ipairs(out) do
    t.index = i
    t.name = 'V' .. i
  end
  return out
end

---Virage contenant l'abscisse s (ou le plus proche en amont/aval), pour l'affichage « V3 ».
---@param turns geometry.Turn[]
---@param s number
---@return geometry.Turn?
function Line:turnAt(turns, s)
  local best, bestD = nil, math.huge
  for _, t in ipairs(turns) do
    local inside = self:forward(t.sStart, s) <= self:forward(t.sStart, t.sEnd)
    if inside then
      return t
    end
    local d = math.min(math.abs(self:forward(s, t.sStart)), math.abs(self:forward(t.sEnd, s)))
    if d < bestD then
      best, bestD = t, d
    end
  end
  return best
end

return M
