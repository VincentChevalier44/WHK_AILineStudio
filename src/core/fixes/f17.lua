-- F17 Recalculer les bords sur tout le tour (PDR §9, v1.2, problème D17) : sideLeft / sideRight de chaque point =
-- distances aux vrais bords mesurés sur le modèle physique (src/core/track_edges.lua, base « piste »). Jamais
-- sûre : à vérifier par le test en piste.
--
-- Chaque côté est corrigé seul, s'il est mesuré et plausible (au plus SIDE_MAX_M, et au plus SIDE_FACTOR fois le
-- bord médian mesuré sur le tour) ; sinon il garde sa valeur
-- (aucune valeur inventée, aucune interpolation). Zones ouvertes des tracés « freeroam » (Nordschleife Tourist BTG,
-- 18/12/2026 : nappe de route physique de 40 à 50 m sans herbe sur 13 des 33 km) : bords gardés là, corrigés sur
-- le reste. Refus si plus de MISSING_MAX_SHARE des points ne sont corrigés d'aucun côté. Seuls sideLeft et
-- sideRight changent ; tout le reste du fichier est identique.
local spline = require('src/core/spline_io')
local platform = require('src/core/platform')
local te = require('src/core/track_edges')
local hedit = require('src/core/fixes/hints_edit')

local M = {}
local F = spline.F

M.MISSING_MAX_SHARE = 0.5 -- part maximale des points corrigés d'aucun côté
M.SIDE_MAX_M = 20.0 -- m, bord mesuré au-delà : zone ouverte, non retenu
M.SIDE_FACTOR = 3.0 -- bord mesuré au-delà de 3 fois le bord médian du tour : zone ouverte, non retenu
M.CHANGE_EPS_M = 1e-4 -- m, en dessous un bord n'est pas modifié
M.YIELD_EVERY = 8 -- points mesurés entre deux points de reprise (chaque mesure sonde deux rayons)

---Applique F17 (contrat docs/interfaces.md).
---@param bundle table
---@param _ table        -- problème D17 (tout le tour)
---@param ctx table
---@param intensity number?
---@return table? newBundle, table diffOrError
function M.apply(bundle, _, ctx, intensity)
  local rs = ctx.realEdges
  if not rs or rs.state == 'loading' then
    return nil, { key = 'fix.F15.loading' }
  end
  if rs.state ~= 'ready' or not rs.result or not rs.result.usable then
    return nil, rs.err or { key = 'fix.F15.unavailable' }
  end
  local re = rs.result
  local line = ctx.fast
  if not bundle.fast or not line then
    return nil, { key = 'fix.F15.noFast' }
  end
  local n = line.n
  local src = bundle.fast.extra
  local k = math.max(0, math.min(1, intensity or 1))
  local raw, sides = {}, {}
  for i = 0, n - 1 do
    local x, y, z = line:pos(i)
    local nx, nz = line:leftNormal(i)
    local l, r = te.measureAt(re, x, y, z, nx, nz)
    l = l and l <= M.SIDE_MAX_M and l or nil
    r = r and r <= M.SIDE_MAX_M and r or nil
    raw[i] = { l, r }
    sides[#sides + 1] = l
    sides[#sides + 1] = r
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  table.sort(sides)
  local cap = #sides > 0 and M.SIDE_FACTOR * sides[math.floor(#sides / 2) + 1] or M.SIDE_MAX_M
  local values, missing = {}, 0
  for i = 0, n - 1 do
    local l, r = raw[i][1], raw[i][2]
    l = l and l <= cap and l or nil
    r = r and r <= cap and r or nil
    if l or r then
      values[i] = { l, r }
    else
      missing = missing + 1
    end
  end
  if n == 0 or missing > M.MISSING_MAX_SHARE * n then
    return nil, { key = 'fix.F17.unmeasured', params = { n = missing, total = n } }
  end
  local doc, first, last
  for i = 0, n - 1 do
    local v = values[i]
    if v then
      local ev0 = src[i].v
      local l0, r0 = ev0[F.sideLeft], ev0[F.sideRight]
      -- Côté non mesuré : valeur d'origine gardée telle quelle.
      local l1 = v[1] and l0 + k * (v[1] - l0) or l0
      local r1 = v[2] and r0 + k * (v[2] - r0) or r0
      -- Ancienne valeur non finie : remplacée telle quelle (le mélange donnerait NaN).
      if v[1] and l0 ~= l0 then
        l1 = v[1]
      end
      if v[2] and r0 ~= r0 then
        r1 = v[2]
      end
      local changed = (v[1] and (math.abs(l1 - l0) > M.CHANGE_EPS_M or l0 ~= l0))
        or (v[2] and (math.abs(r1 - r0) > M.CHANGE_EPS_M or r0 ~= r0))
      if changed then
        doc = doc or spline.clone(bundle.fast)
        local ev = doc.extra[i].v
        ev[F.sideLeft], ev[F.sideRight] = l1, r1
        first = first or i
        last = i
      end
    end
    if i % 4096 == 0 then
      platform.yield()
    end
  end
  if not doc then
    return nil, { key = 'fix.F15.nothing' }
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
      kept = missing,
    }
end

return M
