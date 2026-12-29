-- D13 Vitesse stands > limite (PDR §8) : dans la zone limitée de pit_lane, vitesse IA > limite − 1 km/h.
-- Limite : ctx.game.pitSpeedKmh (V-08 : ac.getSim().pitsSpeedLimit en jeu, 80 km/h par défaut).
--
-- Zone limitée : ctx.game.pitLimiter = { sFrom, sTo } (abscisses pit_lane, réglée dans l'éditeur des stands) si
-- fournie. Sinon, les tronçons déclarés IS_PITLANE sous la ligne sont mesurés séparément sur le maillage KN5.
-- Sans mesure physique, repli sur la plus longue suite continue de points de pit_lane à plus de PIT_SEPARATION_M de
-- fast_lane (la voie des stands séparée de la piste), d'au moins ZONE_MIN_M. Mesuré sur les fixtures Kunos : à 12 m,
-- la zone reste dans la partie lente de la voie (Laguna Seca, Brands Hatch GP et Indy, Vallelunga) ; à 8 m, elle
-- englobe l'entrée encore rapide (jusqu'à 84 km/h à Brands Hatch Indy). Limites connues : Silverstone GP (entrée et
-- sortie longues et séparées de la piste, jusqu'à 102 km/h, comptées dans la zone) et Nordschleife (voie à moins de
-- 9,3 m de la piste : pas de zone, contrôle non évalué). Toute zone estimée est signalée comme telle.
local platform = require('src/core/platform')
local spline = require('src/core/spline_io')

local M = {}
local F = spline.F

M.DEFAULT_LIMIT_KMH = 80 -- km/h, limite par défaut (V-08)
M.MARGIN_KMH = 1 -- km/h, marge sous la limite (PDR §8)
M.PIT_SEPARATION_M = 12 -- m, distance à fast_lane au-delà de laquelle un point est dans la voie séparée
M.ZONE_MIN_M = 100 -- m, longueur minimale d'une zone estimée
M.RUN_MERGE_M = 10 -- m, deux dépassements plus proches forment un seul problème
M.VMIN_VALID_MS = 1.0 -- m/s, en dessous : vitesse absente
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

local KMH = 3.6 -- (km/h) / (m/s)

function M.limit(game)
  local v = game and tonumber(game.pitSpeedKmh)
  if v and v > M.MARGIN_KMH and v < math.huge then
    return v, game.pitSpeedKnown == true
  end
  return M.DEFAULT_LIMIT_KMH, false
end

---Zone limitée estimée sur pit_lane (voir l'en-tête), ou nil si aucune suite assez longue.
---@param pit geometry.Line
---@param fast geometry.Line
---@return {sFrom:number, sTo:number, first:integer, last:integer}?
function M.estimateZone(pit, fast)
  local best, bestLen = nil, 0
  local first
  for i = 0, pit.n do
    local far = false
    if i < pit.n then
      local x, y, z = pit:pos(i)
      local p = fast:project(x, z, M.PIT_SEPARATION_M + 5, y)
      far = not p or p.dist > M.PIT_SEPARATION_M
    end
    if far and not first then
      first = i
    elseif not far and first then
      local len = pit.s[i - 1] - pit.s[first]
      if len > bestLen then
        best, bestLen = { first = first, last = i - 1 }, len
      end
      first = nil
    end
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  if not best or bestLen < M.ZONE_MIN_M then
    return nil
  end
  best.sFrom, best.sTo = pit.s[best.first], pit.s[best.last]
  return best
end

-- Les limites de la surface sont une proposition. Le déclenchement du limiteur dépend
-- des roues et de la session. Une estimation ne donne jamais droit à une correction sûre.
local function physicalZones(pit, re)
  local sample = require('src/core/track_edges').surfaceAt
  local function inside(x, y, z)
    local key = sample(re.index, x, y, z, 1.5)
    return key and re.keys[key] and re.keys[key].pitlane == true or false
  end
  -- Chercher le dernier point du côté stands, à moins de 10 cm de la transition.
  local function boundary(a, b)
    for _ = 1, 12 do
      if math.abs(b-a) <= 0.1 then break end
      local mid = (a + b) / 2
      if inside(pit:pointAt(mid)) then a = mid else b = mid end
    end
    return a
  end
  local ranges, first = {}
  for i = 0, pit.n do
    local hit = i < pit.n and inside(pit:pos(i))
    if hit and not first then
      first = i
    elseif not hit and first then
      local a, b = pit.s[first], pit.s[i-1]
      if first > 0 then a = boundary(a, pit.s[first-1]) end
      if i < pit.n then b = boundary(b, pit.s[i]) end
      if b-a > 1 then
        ranges[#ranges+1] = { sFrom=a, sTo=b, first=first, last=i-1, estimated=true, source='surface' }
      end
      first = nil
    end
    if i % 128 == 0 then platform.yield() end
  end
  return ranges
end

function M.surfaces(pit, state)
  local re = state and state.state == 'ready' and state.result
  if not (re and not re.partial and re.index and re.keys) then return nil end
  if re.pitDoc ~= pit.doc then
    local ranges = physicalZones(pit, re)
    re.pitDoc, re.pitZones = pit.doc, ranges
  end
  return re.pitZones
end

---Même arbitrage pour l'éditeur et le diagnostic. Ne jamais réunir deux zones disjointes.
function M.zones(pit, fast, manual, state)
  if not pit or pit.n < 2 then return {} end
  if type(manual) == 'table' and type(manual.sFrom) == 'number' and type(manual.sTo) == 'number'
      and math.abs(manual.sFrom) < math.huge and math.abs(manual.sTo) < math.huge then
    local a, b = math.max(0, manual.sFrom), math.min(pit.s[pit.n - 1], manual.sTo)
    if b > a then return {{sFrom=a, sTo=b, estimated=false, source='manual'}} end
  end
  local zones = M.surfaces(pit, state)
  if zones and #zones > 0 then return zones end
  local fallback = fast and M.estimateZone(pit, fast)
  if not fallback then return {} end
  fallback.estimated, fallback.source = true, 'distance'
  return {fallback}
end

---Contrôle D13.
---@param bundle table
---@param ctx table
---@return table[]? problems
---@return table? skipReason
function M.check(bundle, ctx)
  local pit = ctx.pit
  if not bundle.pit or not pit or pit.n < 2 then
    return nil, { key = 'diag.common.noPit' }
  end
  local game = ctx.game or {}
  local e = pit.doc.extra
  local anySpeed = false
  for i = 0, pit.n - 1 do
    if e[i].v[F.speed] >= M.VMIN_VALID_MS then
      anySpeed = true
      break
    end
  end
  if not anySpeed then
    return nil, { key = 'diag.D13.noSpeed' }
  end
  local limitKmh, limitKnown = M.limit(game)
  local zones = M.zones(pit, ctx.fast, game.pitLimiter, ctx.realEdges)
  if #zones == 0 then
    return nil, { key = ctx.fast and 'diag.D13.noZone' or 'diag.common.noFast' }
  end
  local estimated = zones[1].estimated
  local vMaxAllowed = (limitKmh - M.MARGIN_KMH) / KMH
  local runs, cur, j = {}, nil, 1
  for i = 0, pit.n - 1 do
    local s = pit.s[i]
    while zones[j] and s > zones[j].sTo do j = j+1 end
    local zone = zones[j]
    if not zone then break end
    if s >= zone.sFrom and e[i].v[F.speed] > vMaxAllowed + 1e-5 then
      if cur and cur.zone == zone and s - pit.s[cur.last] < M.RUN_MERGE_M then
        cur.last = i
      else
        cur = { first = i, last = i, zone = zone }
        runs[#runs + 1] = cur
      end
    end
    if i % M.YIELD_EVERY == 0 then platform.yield() end
  end
  local key = 'diag.D13.detail'
  if zones[1].source == 'surface' then
    key = limitKnown and 'diag.D13.detailSurface' or 'diag.D13.detailSurfaceLimit'
  elseif estimated and not limitKnown then
    key = 'diag.D13.detailZoneLimit'
  elseif estimated then
    key = 'diag.D13.detailZone'
  elseif not limitKnown then
    key = 'diag.D13.detailLimit'
  end
  local limit, margin = limitKmh / KMH, M.MARGIN_KMH / KMH
  local out = {}
  for _, r in ipairs(runs) do
    local zone = r.zone
    local vMax = 0
    for i = r.first, r.last do
      vMax = math.max(vMax, e[i].v[F.speed])
    end
    -- Zone estimée : elle peut englober l'entrée ou la sortie des stands (mesuré sur Silverstone). Le problème
    -- reste à revoir et sa correction n'est pas « sûre » tant que la zone n'est pas confirmée dans l'éditeur.
    out[#out + 1] = {
      severity = (estimated or not limitKnown) and 'review' or 'grave',
      file = 'pit_lane',
      where = { sFrom = pit.s[r.first], sTo = pit.s[r.last], line = 'pit' },
      title = { key = 'diag.D13.title', params = { v = vMax } },
      detail = { key = key, params = { v = vMax, limit = limit, margin = margin } },
      metrics = {
        vMax = vMax,
        limit = limit,
        margin = margin,
        limitKnown = limitKnown,
        zoneFrom = zone.sFrom,
        zoneTo = zone.sTo,
        zoneEstimated = estimated,
        zoneSource = zone.source,
      },
      fixId = 'F13',
      safe = not estimated and limitKnown,
    }
  end
  return out
end

return M
