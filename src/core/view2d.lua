-- Vue de dessus d'une ligne (carte du diagnostic, de l'éditeur et des stands) : calculs purs, sans dessin.
-- Repère : x monde → droite, z monde → bas, comme la carte map.png du jeu (pixel = (x + X_OFFSET) / SCALE).
-- Les coordonnées écran sont en unités logiques (1440 × 900) ; le dessin les convertit en pixels.
local M = {}

M.MIN_ZOOM = 0.02 -- unités logiques par mètre (vue d'un tracé de 50 km)
M.MAX_ZOOM = 60 -- unités logiques par mètre (détail d'un point)
M.DECIMATE = 1.5 -- unités logiques : écart minimal entre deux sommets dessinés

---@class view2d.View
---@field x number    -- cadre de la vue (logique)
---@field y number
---@field w number
---@field h number
---@field cx number   -- point monde au centre du cadre
---@field cz number
---@field k number    -- unités logiques par mètre
---@field rot number  -- rotation de la vue (rad), 0 = nord du jeu en haut
local View = {}
View.__index = View

---Nouvelle vue.
---@return view2d.View
function M.new()
  return setmetatable({ x = 0, y = 0, w = 100, h = 100, cx = 0, cz = 0, k = 1, rot = 0 }, View)
end

---Place le cadre (à chaque frame, la mise en page peut changer).
function View:frame(x, y, w, h)
  self.x, self.y, self.w, self.h = x, y, w, h
end

---Monde → écran logique.
---@return number, number
function View:toScreen(wx, wz)
  local dx, dz = wx - self.cx, wz - self.cz
  if self.rot ~= 0 then
    local c, s = math.cos(self.rot), math.sin(self.rot)
    dx, dz = dx * c - dz * s, dx * s + dz * c
  end
  return self.x + self.w / 2 + dx * self.k, self.y + self.h / 2 + dz * self.k
end

---Écran logique → monde.
---@return number, number
function View:toWorld(sx, sy)
  local dx, dz = (sx - self.x - self.w / 2) / self.k, (sy - self.y - self.h / 2) / self.k
  if self.rot ~= 0 then
    local c, s = math.cos(-self.rot), math.sin(-self.rot)
    dx, dz = dx * c - dz * s, dx * s + dz * c
  end
  return self.cx + dx, self.cz + dz
end

---Cadre la boîte monde {minX, minZ, maxX, maxZ} avec une marge (logique).
---@param b number[]
---@param pad number?
function View:fit(b, pad)
  pad = pad or 16
  local bw, bh = math.max(1, b[3] - b[1]), math.max(1, b[4] - b[2])
  local k = math.min((self.w - 2 * pad) / bw, (self.h - 2 * pad) / bh)
  self.k = math.max(M.MIN_ZOOM, math.min(M.MAX_ZOOM, k))
  self.cx, self.cz = (b[1] + b[3]) / 2, (b[2] + b[4]) / 2
  self.rot = 0
end

---Zoom d'un facteur autour d'un point écran (le point monde sous la souris reste en place).
function View:zoomAt(sx, sy, factor)
  local wx, wz = self:toWorld(sx, sy)
  self.k = math.max(M.MIN_ZOOM, math.min(M.MAX_ZOOM, self.k * factor))
  local nx, nz = self:toScreen(wx, wz)
  self:pan(nx - sx, nz - sy)
end

---Déplace la vue d'un vecteur écran (logique).
function View:pan(dx, dy)
  if self.rot ~= 0 then
    local c, s = math.cos(-self.rot), math.sin(-self.rot)
    dx, dy = dx * c - dy * s, dx * s + dy * c
  end
  self.cx, self.cz = self.cx + dx / self.k, self.cz + dy / self.k
end

---Le point écran est-il dans le cadre ?
function View:contains(sx, sy)
  return sx >= self.x and sy >= self.y and sx <= self.x + self.w and sy <= self.y + self.h
end

---Boîte monde d'une ligne geometry.Line (ou nil).
---@param line geometry.Line?
---@param box number[]?   -- boîte à étendre
---@return number[]?
function M.bounds(line, box)
  if not line or line.n == 0 then
    return box
  end
  local p = line.doc.points
  local b = box or { math.huge, math.huge, -math.huge, -math.huge }
  for i = 0, line.n - 1 do
    local x, z = p[i].x, p[i].z
    if x < b[1] then
      b[1] = x
    end
    if z < b[2] then
      b[2] = z
    end
    if x > b[3] then
      b[3] = x
    end
    if z > b[4] then
      b[4] = z
    end
  end
  return b
end

---Sommets à dessiner : indices de la plage [i0, i1] dont l'écart écran au précédent gardé dépasse le seuil.
---Les deux extrémités sont toujours gardées. Renvoie des tableaux parallèles (sx, sy, idx).
---@param view view2d.View
---@param line geometry.Line
---@param i0 integer?
---@param i1 integer?
---@param minDist number?
---@return number[], number[], integer[]
function M.decimate(view, line, i0, i1, minDist)
  local p = line.doc.points
  i0, i1 = i0 or 0, i1 or (line.n - 1)
  minDist = minDist or M.DECIMATE
  local d2 = minDist * minDist
  local xs, ys, idx = {}, {}, {}
  local lx, ly
  for i = i0, i1 do
    local sx, sy = view:toScreen(p[i].x, p[i].z)
    if not lx or i == i1 or (sx - lx) ^ 2 + (sy - ly) ^ 2 >= d2 then
      xs[#xs + 1], ys[#ys + 1], idx[#idx + 1] = sx, sy, i
      lx, ly = sx, sy
    end
  end
  return xs, ys, idx
end

---Sommet dessiné le plus proche d'un point écran, à moins de r (logique) : recherche linéaire sur la sortie de
---decimate (bornée par le nombre de sommets visibles, jamais par la taille de la ligne).
---@param xs number[]
---@param ys number[]
---@param idx integer[]
---@param sx number
---@param sy number
---@param r number
---@return integer?, number?   -- indice du point, distance écran
function M.pick(xs, ys, idx, sx, sy, r)
  local best, bd = nil, r * r
  for j = 1, #xs do
    local d = (xs[j] - sx) ^ 2 + (ys[j] - sy) ^ 2
    if d <= bd then
      best, bd = idx[j], d
    end
  end
  return best, best and math.sqrt(bd) or nil
end

return M
