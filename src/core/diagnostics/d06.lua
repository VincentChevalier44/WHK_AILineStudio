-- D06 Accélération impossible (PDR §8) : l'accélération demandée par la vitesse enregistrée de fast_lane, sur une
-- fenêtre glissante, dépasse a_long(catégorie) × 1,10. Évalué pour chaque catégorie cochée ; un problème par passage.
-- Estimation (modèle §9.6) : le test en piste fait foi.
--
-- Ce module porte aussi les outils communs à D06 et D07 (nettoyage des vitesses, fenêtre, passages).
--
-- Nettoyage des vitesses : certaines lignes (Kunos Silverstone GP : 139 points) contiennent des « trous »
-- d'enregistrement : la vitesse tombe à 0 sur 1 à 16 points (≈ 24 m) puis revient, avec des valeurs de transition
-- (gas chute dans la même proportion). Ces trous demanderaient des accélérations de 100 à 260 m/s² : ce sont des
-- défauts de mesure, pas des passages. Règle : un point sous VMIN_VALID_MS est absent ; un saut entre deux points
-- consécutifs au-delà de SPIKE_MS2 (bien au-dessus de toute limite, F1 comprise : 45 × 1,05 = 47,25 m/s²) est une
-- rupture ; une rupture suivie d'une rupture de sens opposé à moins de DROPOUT_MAX_M délimite un trou (ou un pic)
-- dont les points sont absents ; les points de transition au bord d'un trou (saut au-delà de TRANSITION_MS2 vers le
-- point extérieur) le sont aussi. Les points absents prennent une vitesse interpolée en abscisse entre les points
-- valides voisins ; la ligne elle-même n'est jamais modifiée. Une rupture isolée (marche réelle) est gardée.
local spline = require('src/core/spline_io')
local speed = require('src/core/speed_model')
local platform = require('src/core/platform')
local ffi = require('ffi')

local M = {}
local F = spline.F

M.WINDOW_M = 20 -- m, fenêtre glissante de l'accélération demandée (speed_model.demanded)
M.ACCEL_FACTOR = 1.10 -- sans unité, tolérance sur a_long (PDR §8)
M.RUN_MERGE_M = 15 -- m, deux dépassements plus proches forment un seul passage
M.VMIN_VALID_MS = 1.0 -- m/s, en dessous : vitesse absente (trou d'enregistrement)
M.SPIKE_MS2 = 60 -- m/s², saut entre deux points consécutifs considéré comme une rupture de mesure
M.DROPOUT_MAX_M = 40 -- m, longueur maximale d'un trou (ou d'un pic) entre deux ruptures de sens opposé
-- Bords d'un trou : sur les fixtures, aucun segment valide ne dépasse 24 m/s² (Monaco) ; les points de transition
-- d'un trou donnent 46 à 260 m/s².
M.TRANSITION_MS2 = 30 -- m/s², saut minimal entre un point de bord et son voisin extérieur
M.EDGE_MAX_POINTS = 2 -- points de transition au plus de chaque côté d'un trou
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

---Catégories cochées, dans l'ordre de speed_model.CAT_ORDER.
---@param ctx table
---@return string[]
function M.checkedCats(ctx)
  local out = {}
  local cats = ctx.cats or {}
  for _, c in ipairs(speed.CAT_ORDER) do
    if cats[c] then
      out[#out + 1] = c
    end
  end
  return out
end

---Fin de la fenêtre partant du point i, même règle que speed_model.demanded : premier point à au moins windowM
---mètres (ou bout de ligne ouverte).
---@param line geometry.Line
---@param i integer
---@param windowM number
---@return integer j, number dist  -- indice de fin (ramené dans [0, n)) et distance parcourue (m)
function M.window(line, i, windowM)
  local n = line.n
  local j, dist = i, 0
  while dist < windowM do
    local nj = j + 1
    if not line.closed and nj >= n then
      break
    end
    dist = dist + line:dist(j, nj)
    j = nj
    if j - i >= n then
      break
    end
  end
  return line:wrap(j), dist
end

-- Accélération implicite entre deux points consécutifs (m/s²), 0 si confondus.
local function stepAccel(v0, v1, ds)
  if ds <= 1e-6 then
    return 0
  end
  return (v1 * v1 - v0 * v0) / (2 * ds)
end

---Vitesses nettoyées des trous d'enregistrement (voir l'en-tête). nil si aucun point n'a de vitesse.
---@param line geometry.Line
---@return ffi.cdata*? v        -- double[n], m/s
---@return integer repaired     -- nombre de points remplacés par interpolation
function M.cleanSpeeds(line)
  local n = line.n
  local e = line.doc.extra
  local seam = {}
  local raw = ffi.new('double[?]', n)
  local bad = ffi.new('bool[?]', n)
  local valid = 0
  for i = 0, n - 1 do
    local v = e[i].v[F.speed]
    raw[i] = v
    if v ~= v or v < M.VMIN_VALID_MS then -- NaN compris
      bad[i] = true
    else
      valid = valid + 1
    end
  end
  if valid == 0 then
    return nil, 0
  end
  -- Artefact de couture : un enregistrement peut commencer/finir à basse vitesse
  -- sur la même ligne droite. Ne corriger que le creux borné autour du point 0.
  if line.closed and line.total > 200 and line:segLen(n-1) < 10 then
    local left = line:locate(line.total-45)
    local right = line:locate(45)
    local before, after = raw[left],raw[right]
    local baseline=math.min(before,after)
    if baseline>20 and math.abs(before-after)<baseline*0.18
      and math.min(raw[0],raw[n-1])<baseline*0.75 then
      local straight=true
      for j=left,n+right do
        if math.abs(line:curvature(j%n))>1/350 then straight=false; break end
      end
      if straight then
        for j=left+1,n+right-1 do
          local i=j%n
          if raw[i]<baseline*0.90 then bad[i]=true; seam[i]=true end
        end
      end
    end
  end
  -- Ruptures : brk[i] = +1 (saut vers le haut) ou −1 (vers le bas) sur le segment i → i+1.
  local segs = line.closed and n or n - 1
  local brk = ffi.new('int8_t[?]', n)
  for i = 0, segs - 1 do
    local a = stepAccel(raw[i], raw[(i + 1) % n], line:dist(i, i + 1))
    if a > M.SPIKE_MS2 then
      brk[i] = 1
    elseif a < -M.SPIKE_MS2 then
      brk[i] = -1
    end
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  -- Appariement : rupture en i, dernière rupture opposée en u à moins de DROPOUT_MAX_M → points i+1 … u absents.
  local k = 0
  while k < segs do
    local d = brk[k]
    if d ~= 0 then
      local u, dist, j = nil, 0, k
      while true do
        j = j + 1
        if j - k >= n or (not line.closed and j >= segs) then
          break
        end
        dist = dist + line:dist(j - 1, j)
        if dist > M.DROPOUT_MAX_M then
          break
        end
        if brk[j % n] == -d then
          u = j
        end
      end
      if u then
        for q = k + 1, u do
          bad[q % n] = true
        end
        k = u + 1
      else
        k = k + 1
      end
    else
      k = k + 1
    end
  end
  -- Bords d'un trou : jusqu'à EDGE_MAX_POINTS points de transition de chaque côté, plus lents que le point suivant
  -- vers l'extérieur avec un saut au-delà de TRANSITION_MS2 (sortie d'un trou étalée sur deux points : 0 → 41 → 59).
  local edge = {}
  for i = 0, n - 1 do
    if bad[i] then
      for dir = -1, 1, 2 do
        for step = 1, M.EDGE_MAX_POINTS do
          local c, o = i + dir * step, i + dir * (step + 1)
          if not line.closed and (o < 0 or o >= n) then
            break
          end
          c, o = c % n, o % n
          if bad[c] or raw[c] >= raw[o] then
            break
          end
          if math.abs(stepAccel(raw[c], raw[o], line:dist(c, o))) <= M.TRANSITION_MS2 then
            break
          end
          edge[#edge + 1] = c
        end
      end
    end
  end
  for _, c in ipairs(edge) do
    bad[c] = true
  end
  -- Interpolation en abscisse entre les points valides voisins (boucle : voisins de part et d'autre du point 0).
  local out = ffi.new('double[?]', n)
  local repaired = 0
  local remaining=0
  for i=0,n-1 do if not bad[i] then remaining=remaining+1 end end
  if remaining==0 then return nil,0 end
  local prev = ffi.new('int32_t[?]', n)
  local nxt = ffi.new('int32_t[?]', n)
  local last = -1
  if line.closed then
    for i = n - 1, 0, -1 do
      if not bad[i] then
        last = i
        break
      end
    end
  end
  for i = 0, n - 1 do
    if not bad[i] then
      last = i
    end
    prev[i] = last
  end
  last = -1
  if line.closed then
    for i = 0, n - 1 do
      if not bad[i] then
        last = i
        break
      end
    end
  end
  for i = n - 1, 0, -1 do
    if not bad[i] then
      last = i
    end
    nxt[i] = last
  end
  for i = 0, n - 1 do
    if not bad[i] then
      out[i] = raw[i]
    else
      repaired = repaired + 1
      local p, q = prev[i], nxt[i]
      if p < 0 then
        out[i] = raw[q]
      elseif q < 0 then
        out[i] = raw[p]
      else
        local dp = line:forward(line.s[p], line.s[i])
        local span = line:forward(line.s[p], line.s[q])
        local t = span > 1e-9 and dp / span or 0
        out[i] = raw[p] + (raw[q] - raw[p]) * t
      end
    end
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  return out, repaired, seam
end

---Passages : suites de points marqués, fusionnées si l'écart est inférieur à mergeM (boucle : à travers le point 0).
---Un passage { first, last } peut avoir first > last s'il traverse le point 0 d'une boucle.
---@param line geometry.Line
---@param flagged fun(i:integer):boolean
---@param mergeM number
---@return {first:integer, last:integer}[]
function M.passages(line, flagged, mergeM)
  local n = line.n
  local runs = {}
  local cur
  for i = 0, n - 1 do
    if flagged(i) then
      if cur then
        cur.last = i
      else
        cur = { first = i, last = i }
        runs[#runs + 1] = cur
      end
    else
      cur = nil
    end
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  local merged = {}
  for _, r in ipairs(runs) do
    local p = merged[#merged]
    if p and line.s[r.first] - line.s[p.last] < mergeM then
      p.last = r.last
    else
      merged[#merged + 1] = r
    end
  end
  -- Boucle : le dernier passage rejoint le premier à travers le point 0.
  if line.closed and #merged >= 2 then
    local a, z = merged[1], merged[#merged]
    if line:forward(line.s[z.last], line.s[a.first]) < mergeM then
      a.first = z.first
      merged[#merged] = nil
    end
  end
  return merged
end

---Parcourt les indices d'un passage (boucle gérée).
---@param line geometry.Line
---@param run {first:integer, last:integer}
---@param fn fun(i:integer)
function M.each(line, run, fn)
  local i = run.first
  local count = 0
  while true do
    fn(i)
    count = count + 1
    if i == run.last or count >= line.n then
      break
    end
    i = (i + 1) % line.n
    if count % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
end

---Contrôle D06.
---@param bundle table
---@param ctx table
---@return table[]? problems
---@return table? skipReason
function M.check(bundle, ctx)
  local line = ctx.fast
  if not bundle.fast or not line then
    return nil, { key = 'diag.common.noFast' }
  end
  local cats = M.checkedCats(ctx)
  if #cats == 0 then
    return {}
  end
  local v = M.cleanSpeeds(line)
  if not v then
    return nil, { key = 'diag.D06.noSpeed' }
  end
  local a = speed.demanded(line, function(i)
    return v[i]
  end, M.WINDOW_M)
  local limit, lowest = {}, math.huge
  for _, c in ipairs(cats) do
    limit[c] = speed.params(c, ctx.calib).aLong * M.ACCEL_FACTOR
    lowest = math.min(lowest, limit[c])
  end
  local runs = M.passages(line, function(i)
    return a[i] > lowest
  end, M.RUN_MERGE_M)
  local out = {}
  for _, run in ipairs(runs) do
    -- Pic du passage (le même pour toutes les catégories : la vitesse enregistrée ne dépend pas de la catégorie).
    local peak, at = -math.huge, run.first
    M.each(line, run, function(i)
      if a[i] > peak then
        peak, at = a[i], i
      end
    end)
    local concerned, byCat, worst, worstRatio = {}, {}, nil, 0
    for _, c in ipairs(cats) do
      byCat[c] = { accel = peak, limit = limit[c] }
      if peak > limit[c] then
        concerned[#concerned + 1] = c
        local r = peak / limit[c]
        if r > worstRatio then
          worst, worstRatio = c, r
        end
      end
    end
    if worst then
      local j, dist = M.window(line, at, M.WINDOW_M)
      local endJ = M.window(line, run.last, M.WINDOW_M)
      local metrics = {
        accel = peak,
        limit = limit[worst],
        cat = worst,
        ratio = worstRatio,
        vFrom = v[at],
        vTo = v[j],
        distance = dist,
        byCat = byCat,
        -- Points à vitesse trop haute : l'arrivée de chaque fenêtre de mesure (une consigne doit les couvrir).
        coverFrom = line.s[M.window(line, run.first, M.WINDOW_M)],
        coverTo = line.s[endJ],
      }
      out[#out + 1] = {
        severity = 'review',
        file = 'fast_lane',
        where = { sFrom = line.s[run.first], sTo = line.s[endJ] },
        title = { key = 'diag.D06.title', params = { accel = peak } },
        detail = {
          key = 'diag.D06.detail',
          params = { accel = peak, limit = limit[worst], vFrom = v[at], vTo = v[j], distance = dist },
        },
        metrics = metrics,
        fixId = 'F06',
        safe = true,
        cats = concerned,
      }
    end
  end
  -- F06 modifie directement les vitesses dans fast_lane.ai : une consigne ai_hints existante
  -- ne doit plus rétrograder D06 en « conseil » ni désactiver la correction automatique.
  return out
end

---Passages couverts par une consigne de vitesse (HINT_n, VALUE < 1) sur toute leur longueur : rétrogradés en
---« conseil », sans correction proposée. Une consigne posée par F06 (ou par le repli de F07) traite le passage,
---mais son effet réel sur l'IA n'est pas confirmé (T-04) : le problème reste visible, au plus bas niveau.
---@param line geometry.Line
---@param hd hints.Doc?
---@param problems table[]
function M.markCovered(line, hd, problems)
  if not hd or line.total <= 0 then
    return
  end
  local zones = {}
  for _, z in ipairs(hd.zones or {}) do
    if
      z.kind == 'HINT'
      and z.start
      and z.finish
      and z.value
      and z.start >= 0
      and z.finish <= 1
      and z.start < z.finish
      and z.value < 1
    then
      zones[#zones + 1] = z
    end
  end
  if #zones == 0 then
    return
  end
  for _, p in ipairs(problems) do
    local m = p.metrics or {}
    local idx = line:indicesBetween(m.coverFrom or p.where.sFrom, m.coverTo or p.where.sTo)
    local worst = 0
    for _, i in ipairs(idx) do
      local f = line.s[i] / line.total
      local v
      for _, z in ipairs(zones) do
        if f >= z.start and f <= z.finish then
          v = z.value -- la dernière zone du fichier l'emporte (même règle que l'éditeur)
        end
      end
      if not v then
        worst = nil
        break
      end
      worst = math.max(worst, v)
    end
    if worst and #idx > 0 then
      p.severity, p.safe, p.fixId = 'advice', false, nil
      p.detail = { key = 'diag.common.hintCovered', params = { value = worst } }
      p.metrics.hintValue = worst
    end
  end
end

return M
