-- F13 Vitesse stands (PDR §9, problème D13) : champ speed de pit_lane.
-- Vitesse visée = limite − TARGET_MARGIN_KMH (PDR §9, §11 « défaut limite − 2 ») dans toute la zone limitée du
-- problème (metrics.zoneFrom … zoneTo, abscisses pit_lane), pas seulement là où D13 a vu un dépassement.
-- Entrée de zone : pour ne pas créer de marche, la vitesse en amont est bornée par la courbe de freinage
-- v ≤ sqrt(v_visée² + 2 · DECEL · distance jusqu'à la zone), avec DECEL la plus petite décélération du modèle
-- §9.6 (tourisme, 11 m/s²) : toutes les voitures de référence la tiennent.
-- Une vitesse n'est jamais augmentée (v' = min(v, borne)) : les points déjà plus lents, ou sans vitesse (trous
-- d'enregistrement), restent tels quels. gas et brake ne sont pas touchés. Intensité k : v' = v + k · (borne − v).
-- La ligne des stands est ouverte : aucun passage par la ligne de départ.
local spline = require('src/core/spline_io')
local speed = require('src/core/speed_model')
local platform = require('src/core/platform')
local hedit = require('src/core/fixes/hints_edit')

local M = {}
local F = spline.F

M.TARGET_MARGIN_KMH = 2 -- km/h sous la limite (PDR §9)
M.DECEL_MS2 = speed.CATS.touring.dMax -- m/s², décélération d'entrée de zone (§9.6, tourisme : la plus faible)
M.CHANGE_EPS_MS = 1e-3 -- m/s, en dessous une vitesse n'est pas modifiée
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

local KMH = 3.6 -- (km/h) / (m/s)

---Applique F13 (contrat docs/interfaces.md).
---@param bundle table
---@param p table        -- problème D13
---@param ctx table
---@param intensity number?
---@return table? newBundle, table diffOrError
function M.apply(bundle, p, ctx, intensity)
  local line = ctx.pit
  if not bundle.pit or not line or line.n < 2 then
    return nil, { key = 'fix.F13.noPit' }
  end
  local m = p.metrics or {}
  local zFrom, zTo, limit = tonumber(m.zoneFrom), tonumber(m.zoneTo), tonumber(m.limit)
  if not zFrom or not zTo or not limit or zFrom ~= zFrom or zTo ~= zTo or zTo <= zFrom or limit <= 0 then
    return nil, { key = 'fix.F13.noZone' }
  end
  local target = limit - M.TARGET_MARGIN_KMH / KMH
  if target <= 0 then
    return nil, { key = 'fix.F13.noZone' }
  end
  local k = math.max(0, math.min(1, intensity or 1))
  local src = bundle.pit.extra
  local doc, first, last
  for i = 0, line.n - 1 do
    local s = line.s[i]
    if s <= zTo then
      local bound = target
      if s < zFrom then
        bound = math.sqrt(target * target + 2 * M.DECEL_MS2 * (zFrom - s))
      end
      local v0 = src[i].v[F.speed]
      if v0 > bound + M.CHANGE_EPS_MS then
        doc = doc or spline.clone(bundle.pit)
        doc.extra[i].v[F.speed] = v0 + k * (bound - v0)
        first = first or i
        last = i
      end
    end
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  if not doc then
    return nil, { key = 'fix.F13.nothing' }
  end
  local out = hedit.shallow(bundle)
  out.pit = doc
  return out,
    {
      files = { 'pit_lane' },
      sFrom = line.s[first],
      sTo = line.s[last],
      geometryChanged = false,
      pointCountChanged = false,
      target = target,
    }
end

return M
