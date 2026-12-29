-- Primitives d'édition d'une ligne IA, communes aux corrections et aux outils de l'éditeur.
-- Copie à l'écriture : chaque fonction qui modifie travaille sur un document déjà cloné par l'appelant
-- (spline_io.clone) ; aucune n'écrit sur disque.
--
-- Champs recalculés après un déplacement de points (PDR §5.1) :
--   point.length : abscisse 3D cumulée (confirmé, V-03), recalculée à partir du premier point touché ;
--   point.id     : 0…n−1 ;
--   forward      : tangente 3D unitaire (confirmé sur fast_lane), recalculée autour des points touchés,
--                  laissée à 0 là où elle valait 0 (pit_lane, ideal_line) ;
--   radius       : rayon du cercle circonscrit en XZ (confirmé sur fast_lane), toujours positif, même règle ;
--   sideLeft/Right : distances (m) aux bords (confirmé, V-03), recalculées pour les points déplacés depuis les
--                  bords de référence (diagnostics : edges.margin), laissées à 0 là où elles valaient 0.
-- Tous les autres champs (rôle non confirmé) sont gardés tels quels : jamais inventés.
local spline = require('src/core/spline_io')

local M = {}
local F = spline.F

-- Rayon donné à un point aligné : plus grand rayon observé sur les fixtures (≈ 1,02 × 10⁶ m, Laguna Seca).
M.RADIUS_STRAIGHT_M = 1e6 -- m
M.SMOOTH_K = 0.35 -- F04 : coefficient du Laplacien (PDR §9)
M.SMOOTH_ITERS = 6 -- F04 : nombre d'itérations

local function wrap(n, closed, i)
  if closed then
    return i % n
  end
  return math.max(0, math.min(n - 1, i))
end

-- Rayon du cercle circonscrit en XZ (positif).
local function circumRadius(a, b, c)
  local abx, abz, bcx, bcz, acx, acz = b.x - a.x, b.z - a.z, c.x - b.x, c.z - b.z, c.x - a.x, c.z - a.z
  local la = math.sqrt(abx * abx + abz * abz)
  local lb = math.sqrt(bcx * bcx + bcz * bcz)
  local lc = math.sqrt(acx * acx + acz * acz)
  local cross = math.abs(abx * bcz - abz * bcx)
  if cross < 1e-9 then
    return M.RADIUS_STRAIGHT_M
  end
  return math.min(M.RADIUS_STRAIGHT_M, la * lb * lc / (2 * cross))
end
M.circumRadius = circumRadius

---Recalcule forward et radius des points i0−1…i1+1, les distances aux bords des points i0…i1 (si edges est
---fourni), puis point.length à partir de i0 et les id.
---@param doc table
---@param closed boolean
---@param i0 integer
---@param i1 integer   -- inclus ; i1 < i0 sur une boucle = plage qui passe par la fin
---@param edges table?  -- bords de référence (diagnostics.edgesFromSides ou bords du jeu) ; edges.sideMargin, si
---                       présent, donne les bords du document avant retouche et sert à la place de edges.margin
function M.refresh(doc, closed, i0, i1, edges)
  if doc.pointToPoint then closed = false end
  local n = doc.n
  local p, e = doc.points, doc.extra
  local span = closed and ((i1 - i0) % n) or (i1 - i0)
  if edges then
    -- Bords du document avant retouche s'ils sont fournis (diagnostics.context), sinon bords de référence.
    local margin = edges.sideMargin or edges.margin
    for j = 0, span do
      local i = wrap(n, closed, i0 + j)
      local ev = e[i].v
      if ev[F.sideLeft] ~= 0 or ev[F.sideRight] ~= 0 then
        local s, mL, mR = margin(p[i].x, p[i].z, p[i].y)
        if s then
          -- Au-delà d'un bord, la distance enregistrée est 0 (jamais négative).
          ev[F.sideLeft], ev[F.sideRight] = math.max(0, mL), math.max(0, mR)
        end
      end
    end
  end
  for j = -1, span + 1 do
    local i = i0 + j
    if closed or (i >= 0 and i < n) then
      i = wrap(n, closed, i)
      local ev = e[i].v
      local prev, nxt = p[wrap(n, closed, i - 1)], p[wrap(n, closed, i + 1)]
      if ev[F.forwardX] ~= 0 or ev[F.forwardY] ~= 0 or ev[F.forwardZ] ~= 0 then
        local dx, dy, dz = nxt.x - prev.x, nxt.y - prev.y, nxt.z - prev.z
        local l = math.sqrt(dx * dx + dy * dy + dz * dz)
        if l > 1e-9 then
          ev[F.forwardX], ev[F.forwardY], ev[F.forwardZ] = dx / l, dy / l, dz / l
        end
      end
      if ev[F.radius] ~= 0 and (closed or (i > 0 and i < n - 1)) then
        ev[F.radius] = circumRadius(prev, p[i], nxt)
      end
    end
  end
  -- Plage qui passe par la fin de la boucle : les points du début ont bougé, tout est recalculé depuis 0.
  local wraps = closed and (i1 < i0 or span >= n - 1)
  M.refreshLength(doc, wraps and 0 or math.max(0, i0))
end

---Recalcule point.length (abscisse 3D cumulée) à partir de l'indice from, et les id.
---Sur une boucle dont la plage passe par la fin, tout est recalculé depuis 0.
---@param doc table
---@param from integer
function M.refreshLength(doc, from)
  local p = doc.points
  local n = doc.n
  from = math.max(0, math.min(n - 1, from or 0))
  if from == 0 then
    p[0].length = 0
  end
  for i = math.max(1, from), n - 1 do
    local a, b = p[i - 1], p[i]
    local dx, dy, dz = b.x - a.x, b.y - a.y, b.z - a.z
    b.length = a.length + math.sqrt(dx * dx + dy * dy + dz * dz)
  end
  for i = 0, n - 1 do
    p[i].id = i
  end
end

---Lissage laplacien (F04) des points listés ; les points voisins hors liste restent fixes, les extrémités
---de la liste sont figées. intensity (0–1) multiplie le coefficient.
---@param doc table
---@param closed boolean
---@param idx integer[]   -- indices consécutifs dans le sens de marche
---@param intensity number?
---@param k number?
---@param iters integer?
---@param edges table?   -- bords de référence : distances aux bords recalculées (voir refresh)
function M.smooth(doc, closed, idx, intensity, k, iters, edges)
  if doc.pointToPoint then closed = false end
  local n = doc.n
  local m = #idx
  if m < 3 then
    return
  end
  k = (k or M.SMOOTH_K) * math.max(0, math.min(1, intensity or 1))
  iters = iters or M.SMOOTH_ITERS
  local p = doc.points
  local xs, ys, zs = {}, {}, {}
  for _ = 1, iters do
    for j = 2, m - 1 do
      local i = idx[j]
      local a, b, c = p[wrap(n, closed, idx[j - 1])], p[i], p[wrap(n, closed, idx[j + 1])]
      xs[j] = b.x + k * ((a.x + c.x) / 2 - b.x)
      ys[j] = b.y + k * ((a.y + c.y) / 2 - b.y)
      zs[j] = b.z + k * ((a.z + c.z) / 2 - b.z)
    end
    for j = 2, m - 1 do
      local b = p[idx[j]]
      b.x, b.y, b.z = xs[j], ys[j], zs[j]
    end
  end
  M.refresh(doc, closed, idx[1], idx[m], edges)
end

---Déplace un point latéralement (le long de la normale gauche horizontale de la ligne, en m).
---@param doc table
---@param line geometry.Line   -- vue de ce document (tangentes calculées avant le déplacement)
---@param i integer
---@param d number             -- m, > 0 vers le bord sideLeft
function M.shiftLateral(doc, line, i, d)
  local nx, nz = line:leftNormal(i)
  local pt = doc.points[i]
  pt.x, pt.z = pt.x + nx * d, pt.z + nz * d
end

---Indices consécutifs couvrant [sFrom − margin, sTo + margin] sur la ligne (sens de marche).
---@param line geometry.Line
---@param sFrom number
---@param sTo number
---@param margin number?
---@return integer[]
function M.window(line, sFrom, sTo, margin)
  margin = margin or 0
  if line.closed then
    -- Un passage donné de 0 à la longueur du tour (ou plus) est le tour entier : le calcul modulo le réduirait à 0.
    local span = (sTo - sFrom >= line.total - 1e-6) and line.total or (line:forward(sFrom, sTo) + 2 * margin)
    if span >= line.total then
      local all = {}
      for i = 0, line.n - 1 do
        all[#all + 1] = i
      end
      return all
    end
    return line:indicesBetween(line:wrapS(sFrom - margin), line:wrapS(sTo + margin))
  end
  return line:indicesBetween(math.max(0, sFrom - margin), sTo + margin)
end

---Atténuation en cosinus (1 au centre, 0 à distance ≥ radius) : déplacement des outils.
---@param dist number
---@param radius number
---@return number
function M.falloff(dist, radius)
  if radius <= 0 or dist >= radius then
    return dist <= 0 and 1 or 0
  end
  return 0.5 * (1 + math.cos(math.pi * dist / radius))
end

return M
