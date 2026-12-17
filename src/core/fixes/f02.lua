-- F02 Recaler sur la piste (PDR §9) : chaque point du passage D02 est replacé, le long de sa normale, au décalage
-- latéral que lui donnent ses propres bords par rapport au centre sondé en jeu (ctx.centre), puis lissage léger.
--
-- Même modèle que D02 : un point à sideLeft du bord sideLeft et à sideRight du bord sideRight est à
-- (sideRight − sideLeft) / 2 du centre, du côté sideLeft. Le décalage relatif est conservé : seul l'écart mesuré −
-- attendu est corrigé ; la position le long de la piste ne change pas.
-- De part et d'autre du passage, la correction de chaque point est atténuée en cosinus sur TAPER_M (pas de cassure).
-- Un point sans bords enregistrés n'est pas jugé par D02 : il n'est pas déplacé par sa propre mesure. Un sondage raté
-- (valeur non finie) ne fabrique aucune valeur : la correction de ce point est interpolée entre celles de ses voisins
-- sondés (déplacement géométrique, aucun champ du fichier n'est inventé).
--
-- Distances aux bords (écart assumé à la règle « toujours passer ctx.edges ») : elles ne sont recalculées que si les
-- bords viennent du jeu (edges.source = 'game'). Les bords 'sides' sont déduits de la ligne d'origine : si c'est elle
-- qui est décalée (cas typique de D02), les recalculer reporterait le décalage dans sideLeft / sideRight et D02 le
-- signalerait encore. Gardées telles quelles, elles restent cohérentes avec le décalage relatif conservé.
-- intensity (0–1) : part de la correction appliquée.
local spline = require('src/core/spline_io')
local edit = require('src/core/edit')
local platform = require('src/core/platform')
local f04 = require('src/core/fixes/f04')

local M = {}
local F = spline.F

M.TAPER_M = 15 -- m, atténuation de la correction de part et d'autre du passage
M.LIGHT_ITERS = 2 -- itérations du lissage léger (k = edit.SMOOTH_K × intensity)
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

local function finite(v)
  return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge
end

---Applique F02 au problème p (D02) ; ne modifie jamais bundle.
---@param bundle table
---@param p table
---@param ctx table
---@param intensity number?
---@return table? newBundle, table diffOrReason
function M.apply(bundle, p, ctx, intensity)
  if not bundle or not bundle.fast then
    return nil, { key = 'diag.common.noFast' }
  end
  if not ctx or type(ctx.centre) ~= 'function' then
    return nil, { key = 'fix.F02.inGameOnly' }
  end
  if not f04.validWhere(p) then
    return nil, { key = 'fix.F04.noWindow' }
  end
  intensity = math.max(0, math.min(1, intensity or 1))
  local line = f04.lineOf(bundle, ctx)
  local whole = f04.isWhole(line, p.where)
  local idx = f04.indices(line, p.where, M.TAPER_M)
  local m = #idx
  if m < 3 then
    return nil, { key = 'fix.F04.noWindow' }
  end
  local src = bundle.fast
  local e = src.extra

  -- Correction mesurée de chaque point (nil : sondage raté ; false : point sans bords, non déplacé).
  local corr, probed = {}, 0
  for k = 1, m do
    if k % M.YIELD_EVERY == 0 then
      platform.yield()
    end
    local i = idx[k]
    local ev = e[i].v
    if ev[F.sideLeft] > 0 or ev[F.sideRight] > 0 then
      local cx, cz = ctx.centre(line.s[i])
      if finite(cx) and finite(cz) then
        local px, _, pz = line:pos(i)
        local nx, nz = line:leftNormal(i)
        local measured = (px - cx) * nx + (pz - cz) * nz
        local expected = (ev[F.sideRight] - ev[F.sideLeft]) / 2
        corr[k] = expected - measured
        probed = probed + 1
      end
    else
      corr[k] = false
    end
  end
  if probed == 0 then
    return nil, { key = 'fix.F02.noProbe' }
  end
  -- Sondages ratés : interpolation linéaire (le long de la fenêtre) entre les voisins sondés.
  local acc = { 0 }
  for k = 2, m do
    acc[k] = acc[k - 1] + line:dist(idx[k - 1], idx[k])
  end
  local prev = nil
  for k = 1, m do
    if corr[k] == nil then
      local nxt = nil
      for k2 = k + 1, m do
        if type(corr[k2]) == 'number' then
          nxt = k2
          break
        end
      end
      if prev and nxt then
        local u = (acc[k] - acc[prev]) / math.max(1e-9, acc[nxt] - acc[prev])
        corr[k] = corr[prev] + (corr[nxt] - corr[prev]) * u
      else
        corr[k] = (prev and corr[prev]) or (nxt and corr[nxt]) or 0
      end
    end
    if type(corr[k]) == 'number' then
      prev = k
    end
  end

  -- Pondération : 1 dans le passage, cosinus au-delà ; extrémités de la fenêtre figées.
  local doc = spline.clone(src)
  local sFrom, sTo = p.where.sFrom, p.where.sTo
  for k = 2, m - 1 do
    local c = corr[k]
    if type(c) == 'number' and c ~= 0 then
      local i = idx[k]
      local w = 1
      if not whole then
        local s = line.s[i]
        local inside = line:forward(sFrom, s) <= line:forward(sFrom, sTo)
        if not inside then
          w = edit.falloff(math.min(line:forward(s, sFrom), line:forward(sTo, s)), M.TAPER_M)
        end
      end
      edit.shiftLateral(doc, line, i, c * w * intensity)
    end
  end
  local edges = ctx.edges and ctx.edges.source == 'game' and ctx.edges or nil
  edit.smooth(doc, true, idx, intensity, edit.SMOOTH_K, M.LIGHT_ITERS, edges)
  local a, b = f04.span(line, idx)
  return f04.finish(bundle, doc, a, b)
end

return M
