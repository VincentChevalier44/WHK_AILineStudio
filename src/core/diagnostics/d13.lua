-- D13 Vitesse stands > limite (PDR §8) : dans la zone limitée de pit_lane, vitesse IA > limite − 1 km/h.
-- Limite : ctx.game.pitSpeedKmh (V-08 : ac.getSim().pitsSpeedLimit en jeu, 80 km/h par défaut).
--
-- Zone limitée : ctx.game.pitLimiter = { sFrom, sTo } (abscisses pit_lane, réglée dans l'éditeur des stands) si
-- fournie. Sinon, estimation : la plus longue suite continue de points de pit_lane à plus de PIT_SEPARATION_M de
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
      local x, _, z = pit:pos(i)
      far = fast:project(x, z).dist > M.PIT_SEPARATION_M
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

-- Zone fournie, bornée à la ligne ; nil si invalide.
local function givenZone(pit, z)
  if type(z) ~= 'table' or type(z.sFrom) ~= 'number' or type(z.sTo) ~= 'number' then
    return nil
  end
  local a, b = math.max(0, z.sFrom), math.min(pit.s[pit.n - 1], z.sTo)
  if a ~= a or b ~= b or b <= a then -- NaN compris
    return nil
  end
  return { sFrom = a, sTo = b }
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
  local limitKmh = tonumber(game.pitSpeedKmh) or M.DEFAULT_LIMIT_KMH
  local limitKnown = game.pitSpeedKnown == true
  local zone = givenZone(pit, game.pitLimiter)
  local estimated = false
  if not zone then
    if not ctx.fast then
      return nil, { key = 'diag.common.noFast' }
    end
    zone = M.estimateZone(pit, ctx.fast)
    if not zone then
      return nil, { key = 'diag.D13.noZone' }
    end
    estimated = true
  end
  -- Seuil en m/s : (limite − marge) km/h.
  local vMaxAllowed = (limitKmh - M.MARGIN_KMH) / KMH
  local over = {}
  for i = 0, pit.n - 1 do
    local s = pit.s[i]
    over[i] = s >= zone.sFrom and s <= zone.sTo and e[i].v[F.speed] > vMaxAllowed
  end
  local runs, cur = {}, nil
  for i = 0, pit.n - 1 do
    if over[i] then
      if cur and pit.s[i] - pit.s[cur.last] < M.RUN_MERGE_M then
        cur.last = i
      else
        cur = { first = i, last = i }
        runs[#runs + 1] = cur
      end
    end
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  local key = 'diag.D13.detail'
  if estimated and not limitKnown then
    key = 'diag.D13.detailZoneLimit'
  elseif estimated then
    key = 'diag.D13.detailZone'
  elseif not limitKnown then
    key = 'diag.D13.detailLimit'
  end
  local limit, margin = limitKmh / KMH, M.MARGIN_KMH / KMH
  local out = {}
  for _, r in ipairs(runs) do
    local vMax = 0
    for i = r.first, r.last do
      vMax = math.max(vMax, e[i].v[F.speed])
    end
    -- Zone estimée : elle peut englober l'entrée ou la sortie des stands (mesuré sur Silverstone). Le problème
    -- reste à revoir et sa correction n'est pas « sûre » tant que la zone n'est pas confirmée dans l'éditeur.
    out[#out + 1] = {
      severity = estimated and 'review' or 'grave',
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
      },
      fixId = 'F13',
      safe = not estimated,
    }
  end
  return out
end

return M
