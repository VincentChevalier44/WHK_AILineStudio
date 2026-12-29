-- D15 Bords aberrants (PDR §8, v1.2) : sideLeft + sideRight > WIDTH_ABERRANT_M sur au moins RUN_MIN_M d'affilée.
-- Le passage signalé est étendu de part et d'autre tant que la largeur dépasse la médiane du tour + EXTEND_M.
--
-- Cas réel : Donington GP (fn_donington/layout_gp) déclare 27 à 390 m de largeur entre 2 850 et 3 700 m pour une
-- piste de 14 à 21 m ; le jeu reprend ces bords tels quels et les IA y quittent la piste. Calibrage sur les 191
-- fast_lane.ai installés : hors Donington GP, aucun passage au-dessus de 80 m ne dépasse 35 m de long ; Donington
-- GP en compte 843 m.
local spline = require('src/core/spline_io')
local platform = require('src/core/platform')

local M = {}
local F = spline.F

M.WIDTH_ABERRANT_M = 80 -- m, largeur totale (sideLeft + sideRight) jugée impossible pour une piste
M.RUN_MIN_M = 100 -- m, longueur minimale d'un passage au-dessus de WIDTH_ABERRANT_M
M.EXTEND_M = 10 -- m, marge au-dessus de la largeur médiane pour étendre le passage
M.YIELD_EVERY = 4000 -- itérations entre deux points de reprise

---Largeur médiane du tour (points sans bords exclus), ou nil.
---@param doc table
---@return number?
function M.medianWidth(doc)
  local w = {}
  local e = doc.extra
  for i = 0, doc.n - 1 do
    local v = e[i].v[F.sideLeft] + e[i].v[F.sideRight]
    if v > 0 then
      w[#w + 1] = v
    end
  end
  if #w == 0 then
    return nil
  end
  table.sort(w)
  return w[math.floor(#w / 2) + 1]
end

---Passages aberrants de la ligne : indices de début et de fin (inclus, éventuellement à travers le point 0).
---@param line geometry.Line
---@return {i1:integer, i2:integer, len:number, maxWidth:number}[] runs
---@return number? median
function M.runs(line)
  local doc, n = line.doc, line.n
  local median = M.medianWidth(doc)
  if not median or n < 3 then
    return {}, median
  end
  local e = doc.extra
  local function width(i)
    i = i % n
    return e[i].v[F.sideLeft] + e[i].v[F.sideRight]
  end
  local extendAbove = median + M.EXTEND_M
  -- Départ du parcours sur un point sain, pour qu'aucun passage ne soit coupé en deux par le point 0.
  local start
  for i = 0, n - 1 do
    if not line.closed or width(i) <= extendAbove then
      start = i
      break
    end
  end
  if not start then
    -- Tout le tour est trop large : un seul passage, le tour entier.
    local mx = 0
    for i = 0, n - 1 do
      mx = math.max(mx, width(i))
    end
    return { { i1 = 0, i2 = n - 1, len = line.total, maxWidth = mx } }, median
  end
  -- Longueur du segment k → k+1 (le dernier segment referme la boucle).
  local function seg(k)
    return line:segLen(k % n)
  end
  local out = {}
  local q = 0
  while q < n do
    local i = start + q
    if width(i) > extendAbove then
      -- Passage étendu [a, b] : tous les points au-dessus de médiane + EXTEND_M.
      local a, b = i, i
      while b + 1 < start + n and width(b + 1) > extendAbove do
        b = b + 1
      end
      -- Plus long tronçon au-dessus du seuil d'aberration à l'intérieur du passage.
      local best, run, mx = 0, nil, 0
      for k = a, b do
        local w = width(k)
        mx = math.max(mx, w)
        if w > M.WIDTH_ABERRANT_M then
          run = run and (run + seg(k - 1)) or 0
          best = math.max(best, run)
        else
          run = nil
        end
      end
      if best >= M.RUN_MIN_M then
        local len = 0
        for k = a, b - 1 do
          len = len + seg(k)
        end
        out[#out + 1] = { i1 = a % n, i2 = b % n, len = len, maxWidth = mx }
      end
      q = b - start + 1
    else
      q = q + 1
    end
    if q % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  return out, median
end

---Contrôle D15.
---@param bundle table
---@param ctx table
---@return table[]? problems
---@return table? skipReason
function M.check(bundle, ctx)
  local line = ctx.fast
  if not bundle.fast or not line then
    return nil, { key = 'diag.common.noFast' }
  end
  local runs, median = M.runs(line)
  if not median then
    return nil, { key = 'diag.common.noEdges' }
  end
  local out = {}
  for _, r in ipairs(runs) do
    out[#out + 1] = {
      severity = 'grave',
      file = 'fast_lane',
      where = { sFrom = line.s[r.i1], sTo = line.s[r.i2] },
      title = { key = 'diag.D15.title', params = { len = r.len } },
      detail = {
        key = 'diag.D15.detail',
        params = { len = r.len, max = r.maxWidth, median = median },
      },
      metrics = { length = r.len, maxWidth = r.maxWidth, medianWidth = median, i1 = r.i1, i2 = r.i2 },
      fixId = 'F15',
      safe = false,
    }
  end
  return out
end

return M
