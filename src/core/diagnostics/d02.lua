-- D02 Alignement sur la piste (PDR §8) : la ligne de course est-elle décalée par rapport à la piste ?
-- Une ligne de course n'est pas au centre, c'est normal : on compare son décalage mesuré par rapport au centre
-- sondé en jeu (ctx.centre) au décalage que lui donnent ses propres bords enregistrés (sideLeft, sideRight).
-- Bords enregistrés : le point est à sideLeft du bord gauche et à sideRight du bord droit, donc à
-- (sideRight − sideLeft) / 2 du centre, du côté sideLeft (normale gauche). Écart = mesuré − attendu.
-- Fenêtres fixes de 100 m depuis le point 0 ; le dernier reste (< 100 m) est rattaché à la fenêtre précédente.
local spline = require('src/core/spline_io')
local platform = require('src/core/platform')

local M = {}
local F = spline.F

M.WINDOW_M = 100 -- m, longueur d'une fenêtre de jugement
M.MEAN_MAX_M = 1.0 -- m, écart moyen absolu toléré sur une fenêtre
M.PEAK_MAX_M = 3.0 -- m, écart absolu maximal toléré sur une fenêtre
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

local function finite(v)
  return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge
end

-- Un point porte-t-il des bords enregistrés ? (ligne enregistrée en roulant : bords nuls, aucune information)
local function hasSides(e, i)
  return e[i].v[F.sideLeft] > 0 or e[i].v[F.sideRight] > 0
end

---Contrôle D02.
---@param bundle table
---@param ctx table
---@return table[]?, table?
function M.check(bundle, ctx)
  local L = ctx.fast
  if not L or not bundle.fast then
    return nil, { key = 'diag.common.noFast' }
  end
  if type(ctx.centre) ~= 'function' then
    return nil, { key = 'diag.common.inGameOnly' }
  end
  local n, e = L.n, L.doc.extra
  local any = false
  for i = 0, n - 1 do
    if hasSides(e, i) then
      any = true
      break
    end
  end
  if not any then
    -- Sans bords, l'écart attendu serait 0 et toute ligne de course hors du centre serait signalée à tort.
    return nil, { key = 'diag.common.noEdges' }
  end

  local W = M.WINDOW_M
  local nb = math.max(1, math.floor(L.total / W))
  local sumAbs, sumSigned, peak, count = {}, {}, {}, {}
  for b = 0, nb - 1 do
    sumAbs[b], sumSigned[b], peak[b], count[b] = 0, 0, 0, 0
  end
  local probed = 0
  for i = 0, n - 1 do
    if i > 0 and i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
    if hasSides(e, i) then
      local s = L.s[i]
      local cx, cz = ctx.centre(s)
      -- Sondage raté en un point : ce point n'est pas jugé (aucune valeur fabriquée).
      if finite(cx) and finite(cz) then
        probed = probed + 1
        local px, _, pz = L:pos(i)
        local nx, nz = L:leftNormal(i)
        local measured = (px - cx) * nx + (pz - cz) * nz
        local expected = (e[i].v[F.sideRight] - e[i].v[F.sideLeft]) / 2
        local dev = measured - expected
        local b = math.min(math.floor(s / W), nb - 1)
        local a = math.abs(dev)
        sumAbs[b] = sumAbs[b] + a
        sumSigned[b] = sumSigned[b] + dev
        count[b] = count[b] + 1
        if a > peak[b] then
          peak[b] = a
        end
      end
    end
  end
  if probed == 0 then
    return nil, { key = 'diag.common.inGameOnly' }
  end

  local bad = {}
  local nbad = 0
  for b = 0, nb - 1 do
    bad[b] = count[b] > 0 and (sumAbs[b] / count[b] > M.MEAN_MAX_M or peak[b] > M.PEAK_MAX_M)
    if bad[b] then
      nbad = nbad + 1
    end
  end
  if nbad == 0 then
    return {}
  end

  -- Regroupement des fenêtres fautives consécutives en passages ; sur la boucle, la dernière et la première
  -- fenêtre se suivent.
  local groups = {}
  if nbad == nb then
    groups[1] = { first = 0, last = nb - 1 }
  else
    local start = L.closed and 0 or -1
    while bad[start] do
      start = start + 1 -- première fenêtre saine : point de départ du balayage
    end
    local cur
    for j = 1, nb do
      local b = (start + j) % nb
      if bad[b] then
        if cur then
          cur.last = b
        else
          cur = { first = b, last = b }
          groups[#groups + 1] = cur
        end
      else
        cur = nil
      end
    end
  end

  local function binFrom(b)
    return b * W
  end
  local function binTo(b)
    return b == nb - 1 and L.total or (b + 1) * W
  end

  local out = {}
  for _, g in ipairs(groups) do
    local sa, ss, pk, c = 0, 0, 0, 0
    local b = g.first
    while true do
      sa, ss, c = sa + sumAbs[b], ss + sumSigned[b], c + count[b]
      pk = math.max(pk, peak[b])
      if b == g.last then
        break
      end
      b = (b + 1) % nb
    end
    local sFrom, sTo = binFrom(g.first), binTo(g.last)
    local len = (nbad == nb) and L.total or L:forward(sFrom, sTo)
    if len == 0 then
      len = L.total
    end
    local mean = sa / c
    out[#out + 1] = {
      severity = 'grave',
      file = 'fast_lane',
      where = { sFrom = sFrom, sTo = sTo, line = 'fast' },
      metrics = { mean = mean, max = pk, shift = ss / c, length = len, samples = c },
      fixId = 'F02',
      safe = false,
      title = { key = 'diag.D02.title', params = {} },
      detail = { key = 'diag.D02.detail', params = { len = len, mean = mean, max = pk } },
    }
  end
  return out
end

return M
