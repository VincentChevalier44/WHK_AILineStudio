-- Contrôles indépendants sur les splines du jeu. Tous les calculs restent en mémoire.
-- luajit tests/math_readonly.lua "D:\...\assettocorsa\content\tracks"
package.path = './?.lua;' .. package.path
local scan = require('src/core/track_scan')
local geometry = require('src/core/geometry')
local speed = require('src/core/speed_model')
local corner = require('src/core/corner_ops')
local F = require('src/core/spline_io').F
local realfs = require('tests/realfs')
realfs.install()
local root = assert(arg[1], 'content/tracks')
local layouts = scan.listAll(root)
assert(#layouts > 0, 'aucun tracé')
local total, maxima = {}, {}
local function check(key, got, want, eps)
  local errorM = math.abs(got - want)
  total[key] = (total[key] or 0) + 1
  maxima[key] = math.max(maxima[key] or 0, errorM)
  assert(errorM <= eps, ('%s : %.14g vs %.14g, delta %.12g'):format(key, got, want, errorM))
end

-- Recherche exhaustive dans le plan, sans supposer que la grille spatiale est correcte.
local function projection(line, x, z, y)
  local p = line.doc.points
  local best = math.huge
  for i = 0, line.n - (line.closed and 1 or 2) do
    local a, b = p[i], p[(i+1)%line.n]
    local dx, dz = b.x - a.x, b.z - a.z
    local xa, za = x - a.x, z - a.z
    local norm = dx*dx + dz*dz
    local u = norm > 0 and math.min(1, math.max(0, (xa*dx + za*dz) / norm)) or 0
    local dy = y and y - ((1-u)*a.y + u*b.y) or 0
    best = math.min(best, (xa-u*dx)^2 + (za-u*dz)^2 + dy^2)
  end
  local exact = math.sqrt(best)
  local q = assert(line:project(x, z, nil, y))
  local a, b = p[q.i], p[(q.i+1)%line.n]
  local dy = y and y - ((1-q.t)*a.y + q.t*b.y) or 0
  check(y and 'projectionAltitude' or 'projectionXZ', math.sqrt(q.dist^2 + dy^2), exact, 1e-7)
  assert(line:project(x, z, exact + 1e-5, y))
  if exact > 1e-4 then assert(not line:project(x, z, exact - 1e-5, y)) end
end

-- Intégration par segments tronqués, sans primitive ni curseur partagé.
local function curvatureAverage(line, at)
  local k, length = line:curvatures(), line.total
  local r = math.min(speed.CURV_SMOOTH_M, line.closed and length/2 or math.huge)
  local a, b = line.s[at] - r, line.s[at] + r
  local area, span = 0, 0
  local function integrate(offset)
    for i = 0, line.n - (line.closed and 1 or 2) do
      local x, y = line.s[i]+offset, line.s[i+1]+offset
      local lo, hi = math.max(x,a), math.min(y,b)
      if hi > lo then
        local u = ((lo + hi) / 2 - x) / (y - x)
        local mean = math.abs(k[i])*(1-u) + math.abs(k[(i+1)%line.n])*u
        span, area = span + hi - lo, area + mean * (hi - lo)
      end
    end
  end
  integrate(0)
  if line.closed and a < 0 then integrate(-length) end
  if line.closed and b > length then integrate(length) end
  return span > 0 and area / span or 0
end

-- Minimum de toutes les contraintes de vitesse propagées depuis tous les autres points.
local function envelope(line, profile, params, at)
  local v2 = math.huge
  for i = 0, line.n-1 do
    local dx = line.s[at] - line.s[i]
    local inc = dx >= 0 and dx*params.aLong or -dx*params.dMax
    if line.closed then
      local back = line.total - math.abs(dx)
      inc = math.min(inc, back * (dx > 0 and params.dMax or params.aLong))
    end
    v2 = math.min(v2, profile.vLat[i]^2 + 2*inc)
  end
  return math.sqrt(v2)
end

local function analyse(doc, fast)
  local line = geometry.line(doc, fast)
  local n, pts = doc.n, doc.points
  local endSegment = n - (line.closed and 1 or 2)
  local len, seconds = 0,0
  local lap, cum = corner.lapTime(line)
  for i = 0, endSegment do
    local a, b = pts[i], pts[(i+1)%n]
    local d = ((b.x-a.x)^2 + (b.y-a.y)^2 + (b.z-a.z)^2)^0.5
    len = len + d
    local v,w=doc.extra[i].v[F.speed],doc.extra[(i+1)%n].v[F.speed]
    local duration=d/math.max((v+w)/2,1)
    -- Intégration dans le temps, distincte du calcul dans l'espace de segmentTime.
    local u=(i%7+1)/8
    local dt=corner.segmentTime(line,lap,cum,i,u)-cum[i]
    if v>=0 and w>=0 and v+w>=2 and duration>1e-8 then
      local accel=(w-v)/duration
      check('distanceIntermediaire',dt*(v+0.5*accel*dt),u*d,1e-6)
    else
      check('tempsPlancher',dt,u*duration,1e-8)
    end
    check('tempsCumule',cum[i],seconds,1e-6)
    seconds=seconds+duration
    check('segment', line:segLen(i), d, 1e-8)
    local tx, tz = line:tangent(i)
    local nx, nz = line:leftNormal(i)
    check('normale', nx^2 + nz^2, 1, 1e-10)
    check('orthogonalite', nx*tx + nz*tz, 0, 1e-10)
    local x, y, z = line:pointAt(len - d*0.5)
    check('milieu', math.max(math.abs(x-0.5*(a.x+b.x)), math.abs(y-0.5*(a.y+b.y)),
      math.abs(z-0.5*(a.z+b.z))), 0, 1e-6)
  end
  check('dureeEnregistree',lap,seconds,1e-6)
  check('longueur', line.total, len, 1e-6)
  if len <= 0 then return end
  if fast then
    for _,tr in ipairs(line:turns()) do
      local row=corner.compareTurn(line,line,tr,lap,cum,lap,cum)
      check('gainIdentique',row.gain,0,1e-10)
    end
  end
  local indices = {0, 1, math.floor(n/5), math.floor(n/2), n-2, n-1}
  for j, i in ipairs(indices) do
    local p = pts[i]
    projection(line,p.x+5.25*j,p.z-3.1*j)
    projection(line,p.x-7.15*j,p.z+2.7*j,p.y+0.25)
  end
  for _, cat in ipairs(speed.CAT_ORDER) do
    local profile, params = speed.profile(line,cat), speed.CATS[cat]
    local time = 0
    for i = 0, endSegment do
      local v, w = profile.v[i], profile.v[(i+1)%n]
      local ds = line.s[i+1] - line.s[i]
      assert(v > 0 and v <= speed.V_CAP_MS + 1e-6, 'plafond de vitesse')
      local change = (w-v)*(w+v)
      local ax = ds > 1e-6 and change/(2*ds) or 0
      check('acceleration', profile.ax[i], ax, 1e-5)
      assert(change <= 2*params.aLong*ds+1e-6 and -change <= 2*params.dMax*ds+1e-6, 'limite segment')
      time = time + 2*ds/(v+w)
    end
    check('temps',speed.lapTime(line,profile),time,1e-8)
    for _, i in ipairs(indices) do
      local k = curvatureAverage(line,i)
      local r = math.max(speed.MIN_RADIUS_M, k > 0 and 1/k or math.huge)
      local v = math.min(speed.V_CAP_MS, math.sqrt(params.aLatG*speed.G*r))
      check('plafondCourbe', profile.vLat[i], v, 1e-5)
      check('vitesse', profile.v[i], envelope(line,profile,params,i), 1e-6)
    end
  end
end

local files, failed = 0, 0
for _, layout in ipairs(layouts) do
  local loaded = scan.load(layout)
  for _, key in ipairs({'fast','pit'}) do
    if loaded[key] then
      files = files + 1
      local ok, msg = pcall(analyse, loaded[key], key == 'fast')
      if not ok then
        print('FAIL', layout.circuit, layout.layout, key, msg)
        failed = failed + 1
      end
    end
  end
  collectgarbage('collect')
end
local keys = {}
for k in pairs(total) do keys[#keys+1] = k end
table.sort(keys)
for _, k in ipairs(keys) do print(k,total[k],('%.4g'):format(maxima[k])) end
print('layouts',#layouts,'splines',files,'failures',failed)
assert(files > 0 and failed == 0)
