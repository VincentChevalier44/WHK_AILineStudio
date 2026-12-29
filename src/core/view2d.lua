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
  local resize=self.w~=w or self.h~=h
  self.x, self.y, self.w, self.h = x, y, w, h
  local f=self.full
  if resize and f and self.k==f.k and self.cx==f.cx and self.cz==f.cz and self.rot==0 then
    self:fit(f.box,f.pad)
  end
end

-- Projection orthographique de la chaussée. Le point de pivot reste fixe
-- au changement d'inclinaison. Le plan horizontal garde son échelle réelle.
function View:relief(line, degrees)
  if not line or line.n < 2 or not degrees or degrees <= 0 then
    if not self.road then return end
    self.road, self.tilt, self.elevation, self.roadVersion, self.hit, self.blocks = nil, nil, nil, nil, nil, nil
    self.cosTilt, self.sinTilt = 1, 0
    return
  end
  if self.road == line and self.tilt == degrees and self.roadVersion == line.s then return end
  self.tilt = math.min(70, degrees)
  self.cosTilt, self.sinTilt = math.cos(math.rad(self.tilt)), math.sin(math.rad(self.tilt))
  self.hit=nil
  if self.road==line and self.roadVersion==line.s then return end
  self.road, self.roadVersion = line, line.s
  local lo, hi = math.huge, -math.huge
  -- Petites enveloppes 3D, communes à toutes les rotations et au zoom.
  local points,blocks=line.doc.points,{}
  for first=0,line.n-2+(line.closed and 1 or 0),48 do
    local last=math.min(first+48,line.n-1+(line.closed and 1 or 0))
    local p=points[first]
    local x0,x1,y0,y1,z0,z1=p.x,p.x,p.y,p.y,p.z,p.z
    for i=first+1,last do
      local q=points[i==line.n and 0 or i]
      x0,x1=math.min(x0,q.x),math.max(x1,q.x)
      y0,y1=math.min(y0,q.y),math.max(y1,q.y)
      z0,z1=math.min(z0,q.z),math.max(z1,q.z)
    end
    lo,hi=math.min(lo,y0),math.max(hi,y1)
    blocks[#blocks+1]={first=first,last=last,x=(x0+x1)/2,y=(y0+y1)/2,z=(z0+z1)/2,
      radius=math.sqrt((x1-x0)^2+(y1-y0)^2+(z1-z0)^2)/2}
  end
  self.blocks=blocks
  self.low,self.high=lo,hi
  self.elevation=self.k>1 and self:height(self.cx,self.cz) or (lo+hi)/2
end

function View:height(x,z)
  local line = self.road
  local q = line:project(x,z)
  local a, b = line.doc.points[q.i], line.doc.points[line:wrap(q.i+1)]
  return a.y + (b.y-a.y)*q.t
end

function View:toScreen(wx, wz, height)
  local dx, dz = wx - self.cx, wz - self.cz
  if self.rot ~= 0 then
    local c, s = math.cos(self.rot), math.sin(self.rot)
    dx, dz = dx * c - dz * s, dx * s + dz * c
  end
  if self.road then
    dz = dz*self.cosTilt - ((height or self:height(wx,wz))-self.elevation)*self.sinTilt
  end
  return self.x + self.w/2 + dx*self.k, self.y + self.h/2 + dz*self.k
end

-- Altitude interpolée sur le segment projeté le plus proche du pointeur.
-- En cas de superposition exacte on retient le niveau supérieur.
function View:pickHeight(dx,dz)
  local hit, line = self.hit, self.road
  if hit and hit.x==dx and hit.z==dz and hit.cx==self.cx and hit.cz==self.cz and hit.rot==self.rot then
    return hit.y
  end
  local c,s = math.cos(self.rot), math.sin(self.rot)
  local ct,st = self.cosTilt,self.sinTilt
  local p = line.doc.points
  local best,h = math.huge,self.elevation
  local distance=math.huge
  for _,block in ipairs(self.blocks) do
    local x,z=block.x-self.cx,block.z-self.cz
    local bx,bz=x*c-z*s,(x*s+z*c)*ct-(block.y-self.elevation)*st
    if (bx-dx)^2+(bz-dz)^2<=(distance+block.radius)^2 then
      local ax,az,ay
      for i=block.first,block.last do
        local v=p[i==line.n and 0 or i]
        local vx,vz=v.x-self.cx,v.z-self.cz
        local qx,qz=vx*c-vz*s,(vx*s+vz*c)*ct-(v.y-self.elevation)*st
        if ax then
          local u,w=qx-ax,qz-az
          local f=math.max(0,math.min(1,((dx-ax)*u+(dz-az)*w)/math.max(1e-12,u*u+w*w)))
          local d=(ax+f*u-dx)^2+(az+f*w-dz)^2
          local y=ay+f*(v.y-ay)
          if d<best or (d==best and y>h) then best,h=d,y end
        end
        ax,az,ay=qx,qz,v.y
      end
      distance=math.sqrt(best)
    end
  end
  self.hit = {x=dx,z=dz,cx=self.cx,cz=self.cz,rot=self.rot,y=h}
  return h
end

function View:toWorld(sx, sy)
  local dx, dz = (sx-self.x-self.w/2)/self.k, (sy-self.y-self.h/2)/self.k
  local height
  if self.road then
    height = self:pickHeight(dx,dz)
    dz = (dz+(height-self.elevation)*self.sinTilt)/self.cosTilt
  end
  if self.rot ~= 0 then
    local c,s = math.cos(self.rot), math.sin(self.rot)
    dx, dz = dx*c+dz*s, dz*c-dx*s
  end
  return self.cx+dx,self.cz+dz,height
end

---Cadre la boîte monde {minX, minZ, maxX, maxZ} avec une marge (logique).
---@param b number[]
---@param pad number?
function View:fit(b, pad)
  pad = pad or 16
  local bw, bh = math.max(1, b[3] - b[1]), math.max(1, b[4] - b[2])
  if self.road then
    local lo,hi=math.huge,-math.huge
    local points=self.road.doc.points
    for i=0,self.road.n-1 do
      local q=points[i]
      if q.x>=b[1] and q.x<=b[3] and q.z>=b[2] and q.z<=b[4] then
        lo,hi=math.min(lo,q.y),math.max(hi,q.y)
      end
    end
    if lo>hi then lo=self:height((b[1]+b[3])/2,(b[2]+b[4])/2);hi=lo end
    self.elevation,self.hit=(lo+hi)/2,nil
    bh=bh*self.cosTilt+(hi-lo)*self.sinTilt
  end
  local k = math.min((self.w - 2 * pad) / bw, (self.h - 2 * pad) / bh)
  self.k = math.max(M.MIN_ZOOM, math.min(M.MAX_ZOOM, k))
  self.cx, self.cz = (b[1] + b[3]) / 2, (b[2] + b[4]) / 2
  self.rot = 0
  self.full={k=self.k,cx=self.cx,cz=self.cz,box=b,pad=pad}
end

---Zoom d'un facteur autour d'un point écran (le point monde sous la souris reste en place).
function View:zoomAt(sx, sy, factor)
  local wx, wz, height = self:toWorld(sx, sy)
  self.k = math.max(M.MIN_ZOOM, math.min(M.MAX_ZOOM, self.k * factor))
  local nx, nz = self:toScreen(wx, wz, height)
  self:pan(nx - sx, nz - sy)
end

---Rotation autour d'un point écran : le monde sous la souris reste fixe.
function View:rotateAt(sx, sy, radians)
  local wx, wz, height = self:toWorld(sx, sy)
  self.rot = (self.rot + radians + math.pi) % (2 * math.pi) - math.pi
  local nx, ny = self:toScreen(wx, wz, height)
  self:pan(nx - sx, ny - sy)
end

---Déplace la vue d'un vecteur écran (logique).
function View:pan(dx, dy)
  if self.road then dy=dy/self.cosTilt end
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
    local sx, sy = view:toScreen(p[i].x, p[i].z, p[i].y)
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
