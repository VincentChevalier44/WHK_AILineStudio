-- Modèle de vitesse (PDR §9.6) : estimation, jamais présentée comme une mesure.
-- v = sqrt(a_lat × R) dans les virages, puis passe avant (accélération) et passe arrière (freinage).
-- Boucle gérée : les passes font deux tours pour que la fin du tour influence le début.
local ffi = require('ffi')

local M = {}

M.G = 9.80665 -- m/s²
-- Plafond physique du modèle : sans lui, une très longue ligne droite donnerait une vitesse sans limite.
M.V_CAP_MS = 100 -- m/s (360 km/h)
M.CURV_SMOOTH_M = 6 -- m, demi-fenêtre de lissage de la courbure (le bruit des points ferait chuter v)
M.MIN_RADIUS_M = 5 -- m, rayon minimal retenu

-- Catégories de référence (PDR §9.6, valeurs initiales).
M.CATS = {
  f1 = { aLatG = 4.5, aLong = 9.5, dMax = 45, drsBonusKmh = 12 },
  gt3 = { aLatG = 1.7, aLong = 6.5, dMax = 15, drsBonusKmh = 0 },
  touring = { aLatG = 1.3, aLong = 4.5, dMax = 11, drsBonusKmh = 0 },
}
M.CAT_ORDER = { 'f1', 'gt3', 'touring' }

---Paramètres d'une catégorie (erreur si inconnue). calib : accélérations mesurées au test en piste pour ce tracé
---(PDR §13, réinjectées ici), par catégorie { aLong, dMax } ; elles remplacent les valeurs initiales.
---@param cat string
---@param calib table<string, {aLong:number?, dMax:number?}>?
---@return table
function M.params(cat, calib)
  local p = assert(M.CATS[cat], 'speed_model : catégorie inconnue ' .. tostring(cat))
  local m = calib and calib[cat]
  if not m then
    return p
  end
  return { aLatG = p.aLatG, aLong = m.aLong or p.aLong, dMax = m.dMax or p.dMax, drsBonusKmh = p.drsBonusKmh }
end

-- Primitive de la courbure absolue interpolée entre deux points. Chaque curseur avance
-- d'un segment à la fois, même dans une séquence de points superposés.
local function integral(line, k)
  local n, total, s = line.n, line.total, line.s
  local index, area = line.closed and -n or 0, 0
  local limit = line.closed and 2 * n or n - 1
  return function(x)
    while index < limit do
      local j = index % n
      local start = s[j] + math.floor(index / n) * total
      local ds = s[j + 1] - s[j]
      local a, b = math.abs(k[j]), math.abs(k[(j + 1) % n])
      if ds > 0 and x < start + ds then
        local u = math.max(0, x - start)
        return area + u * (a + (b - a) * 0.5 * u / ds)
      end
      area = area + ds * (a + b) * 0.5
      index = index + 1
    end
    return area
  end
end

-- Moyenne sur ±6 m, bornée à un tour. Coût linéaire et indépendant du pas des points.
local function smoothCurv(line)
  if line.speedCurvature then return line.speedCurvature end
  local out = ffi.new('double[?]', line.n)
  local total = line.total
  if total > 0 then
    local k = line:curvatures()
    local left, right = integral(line, k), integral(line, k)
    local radius = line.closed and math.min(M.CURV_SMOOTH_M, total * 0.5) or M.CURV_SMOOTH_M
    for i = 0, line.n - 1 do
      local a, b = line.s[i] - radius, line.s[i] + radius
      if not line.closed then a, b = math.max(0, a), math.min(total, b) end
      out[i] = math.max(0, right(b) - left(a)) / (b - a)
    end
  end
  line.speedCurvature = out
  return out
end

-- Plafonds v² en entrée, vitesses m/s en place et accélérations m/s² en sortie.
-- La génération et les estimations doivent respecter les mêmes limites de segment.
function M.envelope(line, v, aLong, dMax, startSpeed)
  local n = line.n
  local laps = line.closed and 2 or 1
  -- Passe avant : v[i+1] ≤ sqrt(v[i]² + 2 a ds).
  if not line.closed and startSpeed and n > 0 then
    v[0] = math.min(v[0], math.max(0, startSpeed) ^ 2)
  end
  for _ = 1, laps do
    local last = line.closed and n or n - 1
    for j = 0, last - 1 do
      local i, ni = j % n, (j + 1) % n
      local ds = line.s[i + 1] - line.s[i]
      local lim = v[i] + 2 * aLong * ds
      if v[ni] > lim then
        v[ni] = lim
      end
    end
  end
  -- Passe arrière : v[i] ≤ sqrt(v[i+1]² + 2 d ds).
  for _ = 1, laps do
    local first = line.closed and n or n - 1
    for j = first - 1, 0, -1 do
      local i, ni = j % n, (j + 1) % n
      local ds = line.s[i + 1] - line.s[i]
      local lim = v[ni] + 2 * dMax * ds
      if v[i] > lim then
        v[i] = lim
      end
    end
  end
  -- Accélération longitudinale résultante (+ accélère, − freine), sur le segment qui part de i.
  local ax = ffi.new('double[?]', n)
  local firstSpeed2 = n > 0 and v[0] or 0
  for i = 0, n - 1 do
    local nextSpeed2 = i + 1 < n and v[i + 1] or firstSpeed2
    local ds = line.s[i + 1] - line.s[i]
    ax[i] = ds > 1e-6 and (nextSpeed2 - v[i]) / (2 * ds) or 0
    v[i] = math.sqrt(v[i])
  end
  return ax
end

---Profil de vitesse estimé.
---@param line geometry.Line
---@param cat string                       -- 'f1' | 'gt3' | 'touring'
---@param opts {drs:table[]?, startSpeed:number?}?   -- drs : zones { start, finish } en fraction du tour
---@return {v:ffi.cdata*, ax:ffi.cdata*, vLat:ffi.cdata*}
function M.profile(line, cat, opts)
  opts = opts or {}
  local p = M.params(cat, opts and opts.calib)
  local n = line.n
  local aLat = p.aLatG * M.G
  local k = smoothCurv(line)
  local vLat = ffi.new('double[?]', n)
  -- Vitesses au carré pendant les passes, puis conversion en m/s une fois par point.
  local v = ffi.new('double[?]', n)
  for i = 0, n - 1 do
    local r = k[i] > 1e-9 and math.max(M.MIN_RADIUS_M, 1 / k[i]) or math.huge
    vLat[i] = math.min(M.V_CAP_MS, math.sqrt(aLat * r))
    v[i] = vLat[i] * vLat[i]
  end
  -- Bonus DRS (F1 seulement) : plafond relevé dans la zone, la vitesse de fin de zone en profite.
  if p.drsBonusKmh > 0 and opts.drs and line.total > 0 then
    local bonus = p.drsBonusKmh / 3.6
    for _, z in ipairs(opts.drs) do
      for i = 0, n - 1 do
        local f = line.s[i] / line.total
        local inZone
        if z.start <= z.finish then
          inZone = f >= z.start and f <= z.finish
        else
          inZone = f >= z.start or (line.closed and f <= z.finish)
        end
        if inZone and k[i] < 1e-3 then
          v[i] = (vLat[i] + bonus) ^ 2
        end
      end
    end
  end
  local ax = M.envelope(line, v, p.aLong, p.dMax, opts.startSpeed)
  return { v = v, ax = ax, vLat = vLat }
end

---Temps au tour estimé (s) d'un profil.
---@param line geometry.Line
---@param prof table
---@return number
function M.lapTime(line, prof)
  local t = 0
  local n = line.n
  local last = line.closed and n or n - 1
  for j = 0, last - 1 do
    local i, ni = j % n, (j + 1) % n
    local vm = (prof.v[i] + prof.v[ni]) / 2
    if vm > 0.1 then
      t = t + (line.s[i + 1] - line.s[i]) / vm
    end
  end
  return t
end

---Accélération longitudinale demandée par une vitesse enregistrée (champ speed de la ligne), lissée sur une
---fenêtre glissante : a(i) = (v(i+w)² − v(i)²) / (2 × distance), avec w ≈ windowM mètres.
---@param line geometry.Line
---@param speedOf fun(i:integer):number   -- vitesse (m/s) au point i
---@param windowM number
---@return ffi.cdata* -- double[n]
function M.demanded(line, speedOf, windowM)
  local n = line.n
  local out = ffi.new('double[?]', n)
  local platform=require('src/core/platform')
  local j=0
  for i=0,n-1 do
    local limit=line.closed and i+n or n-1
    j=math.max(i,j)
    local dist=line.s[j%n]+(j>=n and line.total or 0)-line.s[i]
    while dist<windowM and j<limit do
      j=j+1
      dist=line.s[j%n]+(j>=n and line.total or 0)-line.s[i]
    end
    if dist>1e-6 then
      local v0,v1=speedOf(i),speedOf(j%n)
      out[i]=(v1*v1-v0*v0)/(2*dist)
    end
    if i%2048==0 then platform.yield() end
  end
  return out
end

return M
