-- D16 Données de pilotage non calculées (PDR §8, v1.2) : vitesse, gaz, frein et rayon n'ont chacun que
-- DISTINCT_MAX valeurs différentes ou moins sur tout le tour. Le fichier a été enregistré sans les données que le
-- jeu calcule quand une ligne est enregistrée en roulant (Donington : 28 m/s, gaz 1, frein 0, rayon 1 000 partout).
-- Le cache de CSP reprend cette vitesse telle quelle. Calibrage sur les 191 fast_lane.ai installés : seules les
-- 4 lignes de Donington sont dans ce cas. Pas de correction : l'app ne fabrique pas de données de pilotage.
local spline = require('src/core/spline_io')
local platform = require('src/core/platform')

local M = {}
local F = spline.F

M.DISTINCT_MAX = 2 -- valeurs différentes au plus, par champ, pour juger le champ « non calculé »
M.YIELD_EVERY = 8000 -- itérations entre deux points de reprise

-- Nombre de valeurs différentes d'un champ, arrêté dès qu'il dépasse DISTINCT_MAX.
local function distinct(doc, field)
  local seen, c = {}, 0
  for i = 0, doc.n - 1 do
    local v = doc.extra[i].v[field]
    -- NaN ~= NaN : une clé NaN est impossible, on la compte à part une seule fois.
    local k = v == v and v or 'nan'
    if not seen[k] then
      seen[k] = true
      c = c + 1
      if c > M.DISTINCT_MAX then
        return c
      end
    end
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  return c
end

---Contrôle D16.
---@param bundle table
---@param ctx table
---@return table[]? problems
---@return table? skipReason
function M.check(bundle, ctx)
  local line = ctx.fast
  if not bundle.fast or not line then
    return nil, { key = 'diag.common.noFast' }
  end
  local doc = bundle.fast
  if doc.n < 3 then
    return {}
  end
  for _, f in ipairs({ F.speed, F.gas, F.brake, F.radius }) do
    if distinct(doc, f) > M.DISTINCT_MAX then
      return {}
    end
  end
  local v = doc.extra[0].v[F.speed]
  return {
    {
      severity = 'advice',
      file = 'fast_lane',
      where = { sFrom = 0, sTo = line.total },
      title = { key = 'diag.D16.title' },
      detail = { key = 'diag.D16.detail', params = { speed = v } }, -- m/s (format kmh)
      metrics = { speed = v },
      safe = false,
    },
  }
end

return M
