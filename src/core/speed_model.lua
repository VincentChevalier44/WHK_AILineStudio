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

-- Courbure absolue lissée sur ±CURV_SMOOTH_M (moyenne pondérée par la longueur).
local function smoothCurv(line)
  local n = line.n
  local k = line:curvatures()
  local out = ffi.new('double[?]', n)
  for i = 0, n - 1 do
    local acc, w = math.abs(k[i]), 1
    for dir = -1, 1, 2 do
      local j, dist = i, 0
      while true do
        local nj = j + dir
        if not line.closed and (nj < 0 or nj >= n) then
          break
        end
        dist = dist + line:dist(j, nj)
        if dist > M.CURV_SMOOTH_M or math.abs(nj - i) >= n then
          break
        end
        j = nj
        acc = acc + math.abs(k[line:wrap(j)])
        w = w + 1
      end
    end
    out[i] = acc / w
  end
  return out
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
  local cap = ffi.new('double[?]', n)
  for i = 0, n - 1 do
    local r = k[i] > 1e-9 and math.max(M.MIN_RADIUS_M, 1 / k[i]) or math.huge
    vLat[i] = math.min(M.V_CAP_MS, math.sqrt(aLat * r))
    cap[i] = vLat[i]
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
          inZone = f >= z.start or f <= z.finish
        end
        if inZone and k[i] < 1e-3 then
          cap[i] = math.min(M.V_CAP_MS + bonus, cap[i] + bonus)
        end
      end
    end
  end
  local v = ffi.new('double[?]', n)
  for i = 0, n - 1 do
    v[i] = cap[i]
  end
  local laps = line.closed and 2 or 1
  -- Passe avant : v[i+1] ≤ sqrt(v[i]² + 2 a ds).
  if not line.closed then
    v[0] = math.min(v[0], opts.startSpeed or v[0])
  end
  for _ = 1, laps do
    local last = line.closed and n or n - 1
    for j = 0, last - 1 do
      local i, ni = j % n, (j + 1) % n
      local ds = line:dist(i, ni)
      local lim = math.sqrt(v[i] * v[i] + 2 * p.aLong * ds)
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
      local ds = line:dist(i, ni)
      local lim = math.sqrt(v[ni] * v[ni] + 2 * p.dMax * ds)
      if v[i] > lim then
        v[i] = lim
      end
    end
  end
  -- Accélération longitudinale résultante (+ accélère, − freine), sur le segment qui part de i.
  local ax = ffi.new('double[?]', n)
  for i = 0, n - 1 do
    local ni = line.closed and (i + 1) % n or math.min(n - 1, i + 1)
    local ds = line:dist(i, ni)
    ax[i] = ds > 1e-6 and (v[ni] * v[ni] - v[i] * v[i]) / (2 * ds) or 0
  end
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
      t = t + line:dist(i, ni) / vm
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
  for i = 0, n - 1 do
    local j, dist = i, 0
    while dist < windowM do
      local nj = j + 1
      if not line.closed and nj >= n then
        break
      end
      dist = dist + line:dist(j, nj)
      j = nj
      if j - i >= n then
        break
      end
    end
    if dist > 1e-6 then
      local v0, v1 = speedOf(i), speedOf(line:wrap(j))
      out[i] = (v1 * v1 - v0 * v0) / (2 * dist)
    else
      out[i] = 0
    end
  end
  return out
end

return M
