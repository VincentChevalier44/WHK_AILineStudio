-- D10 Pas de marge en zone DRS (PDR §8) : dans une zone DRS, sideLeft ou sideRight < 1,0 m sur plus de 50 % de la
-- longueur de la zone. Seule la F1 a le DRS : le problème ne concerne que cette catégorie. Jamais sûre (PDR §8) :
-- ouvrir les marges change le comportement des IA sur toute la zone.
--
-- Mesure en longueur, pas en nombre de points : chaque segment i → i+1 est découpé aux bornes de la zone (zone qui
-- traverse le point 0 comprise) et compte comme « sans marge » si la moyenne de sideLeft ou de sideRight à ses deux
-- extrémités est sous MARGIN_MIN_M. Les bords lus sont ceux de la ligne courante (F10 les modifie).
local spline = require('src/core/spline_io')
local drs = require('src/core/drs_io')
local platform = require('src/core/platform')

local M = {}
local F = spline.F

M.MARGIN_MIN_M = 1.0 -- m, marge minimale de chaque côté
M.SHARE_MAX = 0.5 -- fraction de la longueur de la zone au-delà de laquelle le problème est signalé
-- Une zone plus courte n'est pas une vraie zone DRS (Laguna Seca déclare 0 → 0,001, soit 3,6 m : fichier de
-- remplissage) : elle est ignorée.
M.ZONE_MIN_M = 20 -- m
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

-- La ligne a-t-elle des bords (au moins un point avec sideLeft ou sideRight non nul) ? Vérifie tous les points.
local function hasEdges(doc)
  local e = doc.extra
  for i = 0, doc.n - 1 do
    if e[i].v[F.sideLeft] ~= 0 or e[i].v[F.sideRight] ~= 0 then
      return true
    end
  end
  return false
end

---Mesure d'une zone DRS sur la ligne : longueur sans marge et minima des bords.
---@param line geometry.Line
---@param z drs.Zone
---@return {zoneLen:number, tightLen:number, minLeft:number, minRight:number, sFrom:number, sTo:number}
function M.measure(line, z)
  local n, total = line.n, line.total
  local e = line.doc.extra
  local zoneLen = drs.span(z,line.closed) * total
  local sA = z.start * total
  if not line.closed then zoneLen = math.max(0, math.min(zoneLen, total - sA)) end
  local res = {
    zoneLen = zoneLen,
    tightLen = 0,
    minLeft = math.huge,
    minRight = math.huge,
    sFrom = line:wrapS(sA),
    sTo = line:wrapS(sA + zoneLen),
  }
  local k = line:locate(sA)
  -- off : position du début du segment k par rapport au début de la zone (≤ 0 pour le premier segment).
  local off = line.s[k] - line:wrapS(sA)
  local steps = 0
  while off < zoneLen and steps <= n and (line.closed or k < n - 1) do
    local segLen = line.s[k + 1] - line.s[k]
    local a, b = math.max(off, 0), math.min(off + segLen, zoneLen)
    if b > a then
      local k1 = (k + 1) % n
      local l = (e[k].v[F.sideLeft] + e[k1].v[F.sideLeft]) / 2
      local r = (e[k].v[F.sideRight] + e[k1].v[F.sideRight]) / 2
      res.minLeft = math.min(res.minLeft, l)
      res.minRight = math.min(res.minRight, r)
      if l < M.MARGIN_MIN_M or r < M.MARGIN_MIN_M then
        res.tightLen = res.tightLen + (b - a)
      end
    end
    off = off + segLen
    k = (k + 1) % n
    steps = steps + 1
    if steps % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  return res
end

---Contrôle D10.
---@param bundle table
---@param ctx table
---@return table[]? problems
---@return table? skipReason
function M.check(bundle, ctx)
  local line = ctx.fast
  if not bundle.fast or not line then
    return nil, { key = 'diag.common.noFast' }
  end
  local zones = ctx.drs or {}
  -- Seule la F1 a le DRS : sans elle cochée, ou sans zone, rien à évaluer.
  if not (ctx.cats and ctx.cats.f1) or #zones == 0 or line.total <= 0 then
    return {}
  end
  if not hasEdges(line.doc) then
    return nil, { key = 'diag.common.noEdges' }
  end
  local out = {}
  for _, z in ipairs(zones) do
    local m = M.measure(line, z)
    if m.zoneLen >= M.ZONE_MIN_M then
      local share = m.tightLen / m.zoneLen
      if share > M.SHARE_MAX then
        -- Numéro affiché à partir de 1 (ZONE_0 du fichier → zone 1).
        local number = z.index + 1
        out[#out + 1] = {
          severity = 'review',
          file = 'fast_lane',
          where = { sFrom = m.sFrom, sTo = m.sTo },
          title = { key = 'diag.D10.title', params = { zone = number } },
          detail = {
            key = 'diag.D10.detail',
            params = { zone = number, share = share, len = m.zoneLen, gap = M.MARGIN_MIN_M },
          },
          metrics = {
            share = share,
            tightLen = m.tightLen,
            zoneLen = m.zoneLen,
            minLeft = m.minLeft,
            minRight = m.minRight,
            zone = z.index,
          },
          fixId = 'F10',
          safe = false,
          cats = { 'f1' },
        }
      end
    end
  end
  return out
end

return M
