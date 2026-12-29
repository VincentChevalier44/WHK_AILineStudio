-- D05 Hors limites (PDR §8) : point de fast_lane au-delà d'un bord de piste de référence → grave, F05 (sûre).
-- Règle : ctx.edges.margin(x, z, y) donne la distance au bord sideLeft et au bord sideRight (négative au-delà) ;
-- un point est hors limites si l'une des deux est < −BEYOND_TOL_M. Les points hors limites distants de moins de
-- MERGE_M forment un passage, un problème par passage.
-- Le côté (metrics.side) désigne le champ sideLeft / sideRight ; ce n'est pas forcément la gauche du pilote
-- (T-06b non validé) : aucun texte ne dit « gauche » ou « droite ».
-- Une ligne d'origine non modifiée est sa propre référence : ses marges valent sideLeft / sideRight (≥ 0), donc
-- aucun problème (vérifié sur toutes les fixtures).
local platform = require('src/core/platform')

local M = {}

M.BEYOND_TOL_M = 0.1 -- m, dépassement du bord toléré (PDR §8 : « à moins de −0,1 m du bord »)
M.MERGE_M = 10 -- m, points hors limites plus proches regroupés en un seul passage
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

---@param bundle table
---@param ctx table
---@return table[]?, table?
function M.check(bundle, ctx)
  local line = ctx.fast
  if not bundle.fast or not line then
    return nil, { key = 'diag.common.noFast' }
  end
  local edges = ctx.edges
  if not edges or type(edges.margin) ~= 'function' then
    return nil, { key = 'diag.common.noEdges' }
  end
  local groups = {}
  for i = 0, line.n - 1 do
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
    local x, y, z = line:pos(i)
    local sRef, mLeft, mRight = edges.margin(x, z, y)
    if sRef and mLeft and mRight then
      local beyond, side = -mLeft, 'left'
      if -mRight > beyond then
        beyond, side = -mRight, 'right'
      end
      if beyond > M.BEYOND_TOL_M then
        local s = line.s[i]
        local g = groups[#groups]
        if g and s - g.s1 < M.MERGE_M then
          g.s1, g.count = s, g.count + 1
        else
          g = { s0 = s, s1 = s, count = 1, beyond = 0, side = side }
          groups[#groups + 1] = g
        end
        if beyond > g.beyond then
          g.beyond, g.side = beyond, side
        end
      end
    end
  end
  -- Fusion à travers la ligne de départ.
  if line.closed and #groups > 1 and line:forward(groups[#groups].s1, groups[1].s0) < M.MERGE_M then
    local first, last = table.remove(groups, 1), groups[#groups]
    last.s1, last.count = first.s1, last.count + first.count
    if first.beyond > last.beyond then
      last.beyond, last.side = first.beyond, first.side
    end
  end
  local out = {}
  for _, g in ipairs(groups) do
    local pr = { beyond = g.beyond, n = g.count }
    out[#out + 1] = {
      severity = 'grave',
      file = 'fast_lane',
      where = { sFrom = g.s0, sTo = g.s1 },
      metrics = { beyond = g.beyond, side = g.side, count = g.count },
      fixId = 'F05',
      safe = true,
      title = { key = 'diag.D05.title', params = pr },
      detail = { key = 'diag.D05.detail', params = pr },
    }
  end
  return out
end

return M
