-- F05 Ramener sur la piste (PDR §9) : décalage latéral vers l'intérieur jusqu'à bord + TARGET_INSIDE_M, puis F04 sur
-- la fenêtre (passage D05 ± f04.MARGIN_M).
--
-- Décalage : pour chaque point de la fenêtre, ctx.edges.margin donne sa distance au bord sideLeft (mL) et au bord
-- sideRight (mR) ; un point à moins de TARGET_INSIDE_M d'un bord demande un décalage vers l'autre bord
-- (lateral > 0 : vers sideLeft, geometry.SIDE_SIGN). Le décalage appliqué est l'enveloppe des demandes atténuées en
-- cosinus (edit.falloff) sur TAPER_M de part et d'autre : pas de cassure aux limites du passage. Il est borné pour
-- qu'aucun point ne passe à moins de TARGET_INSIDE_M de l'autre bord (sauf si sa propre demande l'exige).
-- Les normales sont celles de la ligne d'entrée (jamais celles de la copie en cours de modification).
-- Le lissage de F04 peut ramener un peu vers l'extérieur les points du passage : les marges sont remesurées et le
-- décalage refait ensuite (SHIFT_PASSES au plus).
-- intensity (0–1) module le lissage seulement : le retour sur la piste est la correction elle-même.
local spline = require('src/core/spline_io')
local edit = require('src/core/edit')
local platform = require('src/core/platform')
local f04 = require('src/core/fixes/f04')

local M = {}

M.TARGET_INSIDE_M = 0.3 -- m, distance visée en deçà du bord (PDR §9)
M.TAPER_M = 15 -- m, atténuation du décalage de part et d'autre (= marge de la fenêtre de F04)
M.CONVERGE_M = 0.1 -- m, demande résiduelle en dessous de laquelle un point est jugé ramené
M.SHIFT_PASSES = 4 -- passes de décalage au plus, avant et après le lissage
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

-- Une passe de décalage sur les points idx (extrémités figées). Renvoie vrai si des points ont bougé.
local function shiftPass(doc, line, idx, acc, edges)
  local m = #idx
  local p = doc.points
  local reqPos, reqNeg, capPos, capNeg, known = {}, {}, {}, {}, {}
  local worst = 0
  for k = 1, m do
    local pt = p[idx[k]]
    local s, mL, mR = edges.margin(pt.x, pt.z, pt.y)
    reqPos[k], reqNeg[k], capPos[k], capNeg[k] = 0, 0, 0, 0
    known[k] = s ~= nil and mL ~= nil and mR ~= nil
    if known[k] then
      -- Trop près du bord sideRight : vers sideLeft (+) ; trop près du bord sideLeft : vers sideRight (−).
      reqPos[k] = math.max(0, M.TARGET_INSIDE_M - mR)
      reqNeg[k] = math.max(0, M.TARGET_INSIDE_M - mL)
      capPos[k] = math.max(0, mL - M.TARGET_INSIDE_M)
      capNeg[k] = math.max(0, mR - M.TARGET_INSIDE_M)
      worst = math.max(worst, reqPos[k], reqNeg[k])
    end
  end
  if worst <= M.CONVERGE_M then
    return false
  end
  -- Enveloppe des demandes atténuées en cosinus (seuls les voisins à moins de TAPER_M comptent).
  local dPos, dNeg = {}, {}
  for k = 1, m do
    dPos[k], dNeg[k] = 0, 0
  end
  local ops = 0
  for k = 1, m do
    if reqPos[k] > 0 or reqNeg[k] > 0 then
      for dir = -1, 1, 2 do
        local k2 = k
        while k2 >= 1 and k2 <= m do
          local dist = math.abs(acc[k2] - acc[k])
          if dist >= M.TAPER_M then
            break
          end
          local f = edit.falloff(dist, M.TAPER_M)
          dPos[k2] = math.max(dPos[k2], reqPos[k] * f)
          dNeg[k2] = math.max(dNeg[k2], reqNeg[k] * f)
          k2 = k2 + dir
          ops = ops + 1
          if ops % M.YIELD_EVERY == 0 then
            platform.yield()
          end
        end
      end
    end
  end
  local movedAny = false
  for k = 2, m - 1 do
    if known[k] then
      local d = dPos[k] - dNeg[k]
      if d > 0 then
        d = math.min(d, math.max(capPos[k], reqPos[k]))
      elseif d < 0 then
        d = math.max(d, -math.max(capNeg[k], reqNeg[k]))
      end
      if d ~= 0 then
        edit.shiftLateral(doc, line, idx[k], d)
        movedAny = true
      end
    end
  end
  return movedAny
end

---Applique F05 au problème p (D05) ; ne modifie jamais bundle.
---@param bundle table
---@param p table
---@param ctx table
---@param intensity number?
---@return table? newBundle, table diffOrReason
function M.apply(bundle, p, ctx, intensity)
  if not bundle or not bundle.fast then
    return nil, { key = 'diag.common.noFast' }
  end
  local edges = ctx and ctx.edges or nil
  if not edges or type(edges.margin) ~= 'function' then
    return nil, { key = 'fix.F05.noEdges' }
  end
  if not f04.validWhere(p) then
    return nil, { key = 'fix.F04.noWindow' }
  end
  intensity = math.max(0, math.min(1, intensity or 1))
  local line = f04.lineOf(bundle, ctx)
  local idx = f04.indices(line, p.where, M.TAPER_M)
  if #idx < 3 then
    return nil, { key = 'fix.F04.noWindow' }
  end
  -- Abscisse le long de la fenêtre (ligne d'entrée), pour l'atténuation.
  local acc = { 0 }
  for k = 2, #idx do
    acc[k] = acc[k - 1] + line:dist(idx[k - 1], idx[k])
  end
  local doc = spline.clone(bundle.fast)
  for _ = 1, M.SHIFT_PASSES do
    if not shiftPass(doc, line, idx, acc, edges) then
      break
    end
  end
  f04.smoothWindow(doc, idx, intensity, nil)
  for _ = 1, M.SHIFT_PASSES do
    if not shiftPass(doc, line, idx, acc, edges) then
      break
    end
  end
  -- Champs dérivés et distances aux bords des points déplacés (extrémités figées : seulement forward et radius).
  edit.refresh(doc, true, idx[2], idx[#idx - 1], edges)
  local sFrom, sTo = f04.span(line, idx)
  return f04.finish(bundle, doc, sFrom, sTo)
end

return M
