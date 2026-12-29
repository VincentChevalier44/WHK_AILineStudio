-- D07 Freinage trop tardif (PDR §8) : la décélération requise par la vitesse enregistrée de fast_lane, sur une
-- fenêtre glissante, dépasse d_max(catégorie) × 1,05. Évalué pour chaque catégorie cochée ; un problème par passage.
-- Vitesses nettoyées des trous d'enregistrement comme pour D06 (src/core/diagnostics/d06.lua).
--
-- DRS (F1 seulement) : si le freinage commence dans une zone DRS ou moins de DRS_UPSTREAM_M après sa fin, la
-- voiture arrive avec l'aileron ouvert : sa vitesse d'arrivée est augmentée du bonus DRS (speed_model, +12 km/h)
-- avant le calcul de la décélération requise. Le bonus ne s'applique qu'aux fenêtres de freinage (vitesse qui baisse).
-- Estimation (modèle §9.6) : le test en piste fait foi.
local speed = require('src/core/speed_model')
local drs = require('src/core/drs_io')
local d06 = require('src/core/diagnostics/d06')
local platform = require('src/core/platform')

local M = {}

M.WINDOW_M = d06.WINDOW_M -- m, même fenêtre que D06
M.DECEL_FACTOR = 1.05 -- sans unité, tolérance sur d_max (PDR §8)
M.RUN_MERGE_M = d06.RUN_MERGE_M -- m
M.DRS_UPSTREAM_M = 200 -- m, distance maximale entre la fin d'une zone DRS et le début du freinage

-- Le point i (début de fenêtre) suit-il une zone DRS ouverte (dans la zone ou à moins de DRS_UPSTREAM_M après) ?
function M.afterDrs(line, zones, i)
  local s = line.s[i]
  local total = line.total
  for _, z in ipairs(zones) do
    if drs.span(z,line.closed)>0 then
      if drs.contains(z,s/total,line.closed) then return true end
      local distance=line:forward(drs.endpoint(z,line.closed)*total,s)
      if distance>=0 and distance<=M.DRS_UPSTREAM_M then return true end
    end
  end
  return false
end

---Contrôle D07.
---@param bundle table
---@param ctx table
---@return table[]? problems
---@return table? skipReason
function M.check(bundle, ctx)
  local line = ctx.fast
  if not bundle.fast or not line then
    return nil, { key = 'diag.common.noFast' }
  end
  local cats = d06.checkedCats(ctx)
  if #cats == 0 then
    return {}
  end
  local v = d06.cleanSpeeds(line)
  if not v then
    return nil, { key = 'diag.D07.noSpeed' }
  end
  local a = speed.demanded(line, function(i)
    return v[i]
  end, M.WINDOW_M)
  local limit = {}
  for _, c in ipairs(cats) do
    limit[c] = speed.params(c, ctx.calib).dMax * M.DECEL_FACTOR
  end
  -- Décélération F1 avec DRS, aux seuls points concernés (table creuse indice → { decel, vFrom }).
  local drsDecel = {}
  local zones = ctx.drs or {}
  local f1 = limit.f1 ~= nil and speed.params('f1').drsBonusKmh > 0 and #zones > 0 and line.total > 0
  if f1 then
    local bonus = speed.params('f1').drsBonusKmh / 3.6
    for i = 0, line.n - 1 do
      if a[i] < 0 and M.afterDrs(line, zones, i) then
        local j, dist = d06.window(line, i, M.WINDOW_M)
        if dist > 1e-6 then
          local v0 = v[i] + bonus
          drsDecel[i] = { decel = (v0 * v0 - v[j] * v[j]) / (2 * dist), vFrom = v0 }
        end
      end
      if i % d06.YIELD_EVERY == 0 then
        platform.yield()
      end
    end
  end
  local function decelOf(c, i)
    if c == 'f1' and drsDecel[i] then
      return drsDecel[i].decel
    end
    return -a[i]
  end
  local runs = d06.passages(line, function(i)
    for _, c in ipairs(cats) do
      if decelOf(c, i) > limit[c] then
        return true
      end
    end
    return false
  end, M.RUN_MERGE_M)
  local out = {}
  for _, run in ipairs(runs) do
    local concerned, byCat, worst, worstRatio, worstAt = {}, {}, nil, 0, nil
    for _, c in ipairs(cats) do
      local peak, at = -math.huge, run.first
      d06.each(line, run, function(i)
        local d = decelOf(c, i)
        if d > peak then
          peak, at = d, i
        end
      end)
      byCat[c] = { decel = peak, limit = limit[c] }
      if peak > limit[c] then
        concerned[#concerned + 1] = c
        local r = peak / limit[c]
        if r > worstRatio then
          worst, worstRatio, worstAt = c, r, at
        end
      end
    end
    if worst then
      local j, dist = d06.window(line, worstAt, M.WINDOW_M)
      local withDrs = worst == 'f1' and drsDecel[worstAt] ~= nil
      local vFrom = withDrs and drsDecel[worstAt].vFrom or v[worstAt]
      local vTo = v[j]
      -- Valeur rapportée exactement cohérente : decel = (vFrom² − vTo²) / (2 × distance) (utilisée par F07).
      local decel = (vFrom * vFrom - vTo * vTo) / (2 * dist)
      local endJ = d06.window(line, run.last, M.WINDOW_M)
      out[#out + 1] = {
        severity = 'grave',
        file = 'fast_lane',
        where = { sFrom = line.s[run.first], sTo = line.s[endJ] },
        title = { key = 'diag.D07.title', params = { decel = decel } },
        detail = {
          key = withDrs and 'diag.D07.detailDrs' or 'diag.D07.detail',
          params = {
            decel = decel,
            limit = limit[worst],
            vFrom = vFrom,
            vTo = vTo,
            distance = dist,
            bonus = speed.params('f1').drsBonusKmh / 3.6,
          },
        },
        metrics = {
          decel = decel,
          limit = limit[worst],
          vFrom = vFrom,
          vTo = vTo,
          distance = dist,
          cat = worst,
          ratio = decel / limit[worst],
          drs = withDrs,
          byCat = byCat,
          -- Points dont la vitesse est trop haute : le départ de chaque fenêtre de mesure.
          coverFrom = line.s[run.first],
          coverTo = line.s[run.last],
        },
        fixId = 'F07',
        safe = true,
        cats = concerned,
      }
    end
  end
  d06.markCovered(line, bundle.hints, out)
  return out
end

return M
