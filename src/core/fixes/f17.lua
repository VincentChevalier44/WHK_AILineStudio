-- F17 Recalculer les bords sur tout le tour (PDR §9, v1.2, problème D17) : sideLeft / sideRight de chaque point =
-- distances aux vrais bords mesurés sur le modèle physique (src/core/track_edges.lua, base « piste »). Jamais
-- sûre : à vérifier par le test en piste.
--
-- Chaque côté est corrigé seul, s'il est mesuré et plausible (au plus SIDE_MAX_M, et au plus SIDE_FACTOR fois le
-- bord médian mesuré sur le tour) ; sinon il garde sa valeur
-- (aucune valeur inventée, aucune interpolation). Zones ouvertes des tracés « freeroam » (Nordschleife Tourist BTG,
-- 18/12/2026 : nappe de route physique de 40 à 50 m sans herbe sur 13 des 33 km) : bords gardés là, corrigés sur
-- le reste. Dégagements asphaltés (même adhérence que la piste : Spa, Raidillon, 19/12/2026, côté droit de 4 à
-- 19 m, IA en tête-à-queue) : là où l'écart entre bord mesuré et bord du fichier saute de plus de STEP_MAX_M d'un
-- point au suivant, le côté garde son bord d'origine jusqu'au retour de cet écart à son niveau d'avant le saut.
-- Mesures isolées (Nordschleife Tourist BTGB, 29/12/2026 : bords de 6 à 15 m sur un ou quelques points au milieu de
-- bords gardés, ligne des IA dentelée) : une suite de points mesurés plus courte que ISOLATED_MAX_M, sans mesure
-- retenue juste avant et juste après, n'est pas retenue.
-- Refus si plus de
-- MISSING_MAX_SHARE des points ne sont corrigés d'aucun côté. Seuls sideLeft et sideRight changent ; tout le reste
-- du fichier est identique.
local spline = require('src/core/spline_io')
local platform = require('src/core/platform')
local te = require('src/core/track_edges')
local hedit = require('src/core/fixes/hints_edit')

local M = {}
local F = spline.F

M.MISSING_MAX_SHARE = 0.5 -- part maximale des points corrigés d'aucun côté
M.SIDE_MAX_M = 20.0 -- m, bord mesuré au-delà : zone ouverte, non retenu
M.SIDE_FACTOR = 3.0 -- bord mesuré au-delà de 3 fois le bord médian du tour : zone ouverte, non retenu
M.STEP_MAX_M = 2.0 -- m, saut d'un bord mesuré entre deux points voisins : début ou fin d'un dégagement
M.PLATEAU_MAX_M = 600 -- m, palier plus long sans retour : élargissement réel de la piste, gardé
M.CHANGE_EPS_M = 1e-4 -- m, en dessous un bord n'est pas modifié
M.YIELD_EVERY = 8 -- points mesurés entre deux points de reprise (chaque mesure sonde deux rayons)
M.ISOLATED_MAX_M = 15 -- m, suite de bords mesurés plus courte, entre deux zones sans mesure : écho isolé, non retenu

---Points d'un côté (1 gauche, 2 droit) situés sur un dégagement. Écart e = bord mesuré − bord du fichier (le bord du
---fichier suit les déplacements de la ligne dans la largeur). Début : e augmente de plus de STEP_MAX_M d'un point au
---suivant ; fin : e revient à moins de STEP_MAX_M de sa valeur d'avant le saut, avant PLATEAU_MAX_M (sinon vraie
---piste plus large, gardée). Tour fermé : deux passages, pour les dégagements à cheval sur le point 0.
---@param meas table   -- meas[i] = { gauche, droit } mesurés (nil : sans mesure)
---@param side integer
---@param line table   -- n, s, total, closed
---@param orig table   -- orig[i] = { gauche, droit } du fichier
---@return table runoff -- runoff[i] == true : point sur un dégagement
function M.runoffs(meas, side, line, orig)
  local n = line.n
  local out, pending, startS, base, prev = {}, nil, nil, nil, nil
  local laps = line.closed and 2 or 1
  for j = 0, laps * n - 1 do
    local i = j % n
    local v, o = meas[i][side], orig[i][side]
    if not v then
      prev = nil
    else
      -- Bord du fichier non fini : écart compté depuis 0.
      local e = v - ((o == o and o) or 0)
      local s = line.s[i] + (j >= n and line.total or 0)
      if prev and not pending and e - prev > M.STEP_MAX_M then
        pending, startS, base = {}, s, prev
      elseif pending and e <= base + M.STEP_MAX_M then
        for _, q in ipairs(pending) do
          out[q] = true
        end
        pending = nil
      end
      if pending then
        if s - startS > M.PLATEAU_MAX_M then
          for _, q in ipairs(pending) do
            out[q] = false
          end
          pending = nil
        else
          pending[#pending + 1] = i
        end
      end
      prev = e
    end
  end
  return out
end

---Points d'un côté portant une mesure isolée : suite de valeurs retenues plus courte que ISOLATED_MAX_M, bordée des
---deux côtés par des points sans valeur retenue. Tour fermé : suites à cheval sur le point 0 comprises.
---@param acc table    -- acc[i] = valeur retenue du côté (nil : aucune)
---@param line table   -- n, s, total, closed
---@return table isolated -- isolated[i] == true : mesure isolée
function M.isolated(acc, line)
  local n, out = line.n, {}
  local first
  for i = 0, n - 1 do
    if acc[i] == nil then
      first = i
      break
    end
  end
  if not first then
    return out
  end
  local runStart
  for j = first + 1, line.closed and first + n or n - 1 do
    local i = j % n
    if acc[i] ~= nil then
      runStart = runStart or j
    elseif runStart then
      local a, b = line.s[runStart % n], line.s[(j - 1) % n]
      if b < a then
        b = b + line.total
      end
      if b - a < M.ISOLATED_MAX_M then
        for k = runStart, j - 1 do
          out[k % n] = true
        end
      end
      runStart = nil
    end
  end
  return out
end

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
  local raw, sides, meas = {}, {}, {}
  for i = 0, n - 1 do
    local x, y, z = line:pos(i)
    local nx, nz = line:leftNormal(i)
    local l, r = te.measureAt(re, x, y, z, nx, nz)
    meas[i] = { l, r }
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
  local orig = {}
  for i = 0, n - 1 do
    orig[i] = { src[i].v[F.sideLeft], src[i].v[F.sideRight] }
  end
  local runL, runR = M.runoffs(meas, 1, line, orig), M.runoffs(meas, 2, line, orig)
  local accL, accR = {}, {}
  for i = 0, n - 1 do
    local l, r = raw[i][1], raw[i][2]
    accL[i] = l and l <= cap and runL[i] ~= true and l or nil
    accR[i] = r and r <= cap and runR[i] ~= true and r or nil
  end
  local isoL, isoR = M.isolated(accL, line), M.isolated(accR, line)
  local values, missing = {}, 0
  for i = 0, n - 1 do
    local l = not isoL[i] and accL[i] or nil
    local r = not isoR[i] and accR[i] or nil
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
