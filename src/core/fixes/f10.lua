-- F10 Ouvrir les marges (PDR §9, problème D10) : sideLeft / sideRight = distance au bord − GUARD_M sur la zone DRS,
-- dans fast_lane. Jamais sûre (PDR §8) : elle change le comportement des IA sur toute la zone.
--
-- Bords : uniquement ceux lus en jeu (ctx.edges.source ~= 'sides', ac.getTrackAISplineSides ou sondage, V-06).
-- Hors jeu, ctx.edges est calculé à partir des champs sideLeft / sideRight de la ligne d'origine eux-mêmes : la
-- « distance au bord » serait alors la marge actuelle et F10 la réduirait de GUARD_M à chaque application (cas
-- circulaire). F10 refuse donc sans bords du jeu.
--
-- La formule du PDR est appliquée telle quelle, dans les deux sens : là où le bord du jeu est plus proche que la
-- marge enregistrée, la marge baisse (les bords du jeu font foi ; une marge plus large que la piste ferait sortir les
-- IA). Une marge n'est jamais négative. Les points sans marge enregistrée (sideLeft = sideRight = 0 : pas
-- d'information) ne sont pas touchés, comme dans edit.refresh. Intensité k : marge = ancienne + k · (visée − ancienne).
local spline = require('src/core/spline_io')
local edit = require('src/core/edit')
local platform = require('src/core/platform')
local hedit = require('src/core/fixes/hints_edit')

local M = {}
local F = spline.F

M.GUARD_M = 0.4 -- m, garde au bord (PDR §9)
M.CHANGE_EPS_M = 1e-4 -- m, en dessous une marge n'est pas modifiée
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

---Applique F10 (contrat docs/interfaces.md).
---@param bundle table
---@param p table        -- problème D10
---@param ctx table
---@param intensity number?
---@return table? newBundle, table diffOrError
function M.apply(bundle, p, ctx, intensity)
  local edges = ctx.edges
  if not edges or edges.source == 'sides' or type(edges.margin) ~= 'function' then
    return nil, { key = 'fix.F10.inGameOnly' }
  end
  local line = ctx.fast
  if not bundle.fast or not line or not p.where then
    return nil, { key = 'fix.F10.noFast' }
  end
  local k = math.max(0, math.min(1, intensity or 1))
  local idx = edit.window(line, p.where.sFrom, p.where.sTo)
  local doc
  local first, last
  for q, i in ipairs(idx) do
    local src = bundle.fast.extra[i].v
    local l0, r0 = src[F.sideLeft], src[F.sideRight]
    if l0 ~= 0 or r0 ~= 0 then
      local x, _, z = line:pos(i)
      local s, mL, mR = edges.margin(x, z)
      if s and mL == mL and mR == mR then
        local l1 = l0 + k * (math.max(0, mL - M.GUARD_M) - l0)
        local r1 = r0 + k * (math.max(0, mR - M.GUARD_M) - r0)
        if math.abs(l1 - l0) > M.CHANGE_EPS_M or math.abs(r1 - r0) > M.CHANGE_EPS_M then
          doc = doc or spline.clone(bundle.fast)
          local ev = doc.extra[i].v
          ev[F.sideLeft], ev[F.sideRight] = l1, r1
          first = first or i
          last = i
        end
      end
    end
    if q % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  if not doc then
    return nil, { key = 'fix.F10.nothing' }
  end
  local out = hedit.shallow(bundle)
  out.fast = doc
  return out,
    {
      files = { 'fast_lane' },
      sFrom = line.s[first],
      sTo = line.s[last],
      geometryChanged = false,
      pointCountChanged = false,
    }
end

return M
