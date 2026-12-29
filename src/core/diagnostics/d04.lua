-- D04 Cassure (PDR §8) : variation de cap brusque entre segments consécutifs de fast_lane → à revoir, F04 (sûre).
--
-- Règle appliquée : un point est une cassure si
--   1. sa variation de cap |h(i)| dépasse HEADING_MAX_RAD (règle du PDR : 8°), et
--   2. elle s'écarte de plus de DEVIATION_MAX_RAD de la tendance locale, moyenne des variations de cap des
--      NEIGHBOURS voisins de chaque côté.
-- Pourquoi la condition 2 : dans une épingle régulière (Monaco, rayon ≈ 10 m, pas 1,5 m) le cap tourne normalement
-- de ≈ 8,6° à chaque point ; la fixture monaco_2020 a deux points à |h| > 8° (max 8,9°) dont l'écart à la tendance
-- est ≤ 1,3°. Écart maximal mesuré sur toutes les fast_lane des fixtures : 3,8° (Silverstone, où |h| < 4°).
-- Une vraie cassure s'en détache nettement : point déplacé latéralement d'un angle a → h = −2a au point,
-- écart ≈ 2,5a ; angle vif θ sur une ligne droite → écart θ.
-- Les cassures distantes de moins de MERGE_M forment un seul problème (fenêtre de F04 : ± 15 m).
-- Les deux points autour du segment de fermeture sont laissés à D01 quand la ligne est ouverte.
local ffi = require('ffi')
local platform = require('src/core/platform')
local d01 = require('src/core/diagnostics/d01')

local M = {}

M.HEADING_MAX_RAD = math.rad(8) -- rad, variation de cap au-delà de laquelle un point peut être une cassure (PDR §8)
M.DEVIATION_MAX_RAD = math.rad(6) -- rad, écart minimal à la tendance locale (mesuré ≤ 3,8° sur lignes saines)
M.NEIGHBOURS = 2 -- points de chaque côté pour la tendance locale
M.MERGE_M = 15 -- m, cassures plus proches regroupées en un seul problème
M.MAX_PROBLEMS = 10 -- au-delà, un seul problème sur tout le tour (non sûr) plutôt que des centaines
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

---Variations de cap (rad) de tous les points ; boucle gérée par geometry.
---@param line geometry.Line
---@return ffi.cdata*  -- double[n]
function M.headings(line)
  local n = line.n
  local h = ffi.new('double[?]', n)
  for i = 0, n - 1 do
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
    h[i] = line:headingChange(i)
  end
  return h
end

---Écart de la variation de cap au point i à la moyenne de ses voisins.
---@param line geometry.Line
---@param h ffi.cdata*
---@param i integer
---@return number  -- rad, signé
function M.deviation(line, h, i)
  local acc, cnt = 0, 0
  for k = 1, M.NEIGHBOURS do
    for _, j in ipairs({ i - k, i + k }) do
      if line.closed or (j >= 0 and j < line.n) then
        acc = acc + h[line:wrap(j)]
        cnt = cnt + 1
      end
    end
  end
  return h[i] - (cnt > 0 and acc / cnt or 0)
end

---@param bundle table
---@param ctx table
---@return table[]?, table?
function M.check(bundle, ctx)
  local line = ctx.fast
  if not bundle.fast or not line then
    return nil, { key = 'diag.common.noFast' }
  end
  local n = line.n
  local open = d01.isOpen(line)
  local h = M.headings(line)
  local groups = {}
  for i = 0, n - 1 do
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
    local skip = open and (i == 0 or i == n - 1)
    if not skip and math.abs(h[i]) > M.HEADING_MAX_RAD then
      local dev = math.abs(M.deviation(line, h, i))
      if dev > M.DEVIATION_MAX_RAD then
        local s = line.s[i]
        local g = groups[#groups]
        if g and s - g.s1 < M.MERGE_M then
          g.s1, g.count = s, g.count + 1
        else
          g = { s0 = s, s1 = s, count = 1, dev = 0, angle = 0 }
          groups[#groups + 1] = g
        end
        if dev > g.dev then
          g.dev, g.angle = dev, math.abs(h[i])
        end
      end
    end
  end
  -- Fusion à travers la ligne de départ.
  if line.closed and #groups > 1 and line:forward(groups[#groups].s1, groups[1].s0) < M.MERGE_M then
    local first, last = table.remove(groups, 1), groups[#groups]
    last.s1, last.count = first.s1, last.count + first.count
    if first.dev > last.dev then
      last.dev, last.angle = first.dev, first.angle
    end
  end
  local out = {}
  if #groups > M.MAX_PROBLEMS then
    -- Ligne cassée partout (bruit, ligne mal enregistrée) : un seul problème sur tout le tour, non sûr.
    local worst, total = groups[1], 0
    for _, g in ipairs(groups) do
      total = total + g.count
      if g.dev > worst.dev then
        worst = g
      end
    end
    local pr = { angle = worst.angle, dev = worst.dev, n = total }
    out[1] = {
      severity = 'review',
      file = 'fast_lane',
      where = { sFrom = 0, sTo = line.s[n - 1] },
      metrics = { angle = worst.angle, deviation = worst.dev, count = total, groups = #groups },
      fixId = 'F04',
      safe = false,
      title = { key = 'diag.D04.title', params = pr },
      detail = { key = 'diag.D04.global.detail', params = pr },
    }
    return out
  end
  for _, g in ipairs(groups) do
    local pr = { angle = g.angle, dev = g.dev, n = g.count }
    out[#out + 1] = {
      severity = 'review',
      file = 'fast_lane',
      where = { sFrom = g.s0, sTo = g.s1 },
      metrics = { angle = g.angle, deviation = g.dev, count = g.count },
      fixId = 'F04',
      safe = true,
      title = { key = 'diag.D04.title', params = pr },
      detail = { key = 'diag.D04.detail', params = pr },
    }
  end
  return out
end

return M
