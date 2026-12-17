-- F08 Respecter la ligne blanche (PDR §9) : corrige D08, pit_lane qui coupe une ligne blanche des stands.
-- Lignes blanches : polylignes XZ tracées dans l'éditeur des stands (V-07), ctx.game.whiteLines.entry / .exit.
--
-- Sens de la ligne blanche : elle est orientée dans le sens de marche de pit_lane (produit scalaire entre le segment
-- de pit_lane et le segment de ligne blanche au premier franchissement).
--
-- Côté « stands » (règle géométrique, établie par le sens de marche) :
--   sortie : pit_lane vient des stands ; le côté stands est celui du dernier point AVANT le premier franchissement ;
--   entrée : pit_lane va vers les stands ; le côté stands est celui du premier point APRÈS le dernier franchissement.
-- Un point posé exactement sur la ligne est sauté : on prend le suivant dans la même direction.
--
-- Guide lissé : une polyligne tracée à la main concentre ses changements de cap à ses sommets ; une voie qui la
-- longerait à distance constante garderait ces cassures. La voie suit donc la courbe G obtenue par coupe des coins
-- (Chaikin, CHAIKIN_ITERS itérations, extrémités gardées), à la distance c' = CLEARANCE_M + H, où H majore l'écart
-- entre la ligne blanche et G (sup sur la ligne blanche de la distance à G, échantillonné tous les H_STEP_M, + demi-
-- pas). Inégalité triangulaire : un point à ≥ c' de G est à ≥ CLEARANCE_M de la ligne blanche.
-- u = abscisse le long de G, 0 à son début, longueur L à sa fin, négative avant et > L après (segments extrêmes
-- prolongés, seulement pour un point au-delà d'une extrémité).
--
-- Déplacement d'un point p de pit_lane (pied f sur G, distance signée d > 0 côté stands) :
--   cible = f + d'·σ, σ vecteur unitaire de f vers le côté stands, d' = max lissé(d, c') (raccord C¹ de demi-largeur
--   SOFT_M) : un point déjà à plus de c' + SOFT_M côté stands ne bouge pas ; un point du mauvais côté est amené à c'
--   côté stands ; entre les deux, la transition est douce (pas de cassure à l'amorce).
--   poids w(u) = 1 le long de la ligne blanche (0 ≤ u ≤ L), puis atténuation en cosinus sur RACCORD_MIN_M au-delà de
--   chaque extrémité : la voie suit le côté stands jusqu'à la fin de la ligne blanche (sortie) ou dès son début
--   (entrée), et le raccord avec la ligne d'origine occupe au moins RACCORD_MIN_M : le point se déplace
--   perpendiculairement à G prolongée (son abscisse u ne change pas), la longueur du raccord est donc ≥ RACCORD_MIN_M.
--   p' = p + w·(cible − p), en XZ seulement : la hauteur y est gardée (aucune donnée de relief hors de la ligne).
-- Les points déplacés forment une plage contiguë autour des franchissements ; les extrémités de pit_lane ne bougent
-- jamais (sinon refus : le raccord D09 serait cassé).
--
-- Champs : le nombre de points ne change pas ; speed, gas, brake et tous les champs extra restent ceux du point
-- d'origine. point.length et id sont recalculés (edit.refresh) ; forward et radius valent 0 dans pit_lane (V-03).
-- Intensité : ignorée. Une correction partielle laisserait la ligne blanche franchie (D08 bloque l'enregistrement).
-- Contrôle final : D08 est relancé sur le résultat ; s'il reste un franchissement de cette ligne, ou un nouveau
-- franchissement de l'autre, la correction est refusée plutôt que livrée fausse.
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local edit = require('src/core/edit')
local d08 = require('src/core/diagnostics/d08')

local M = {}

M.RACCORD_MIN_M = 60 -- m, longueur minimale du raccord avec la ligne d'origine (PDR §9)
-- Écart visé entre le centre de la voiture IA et la ligne blanche : demi-largeur d'une voiture (≈ 1,0 m pour 2,0 m de
-- large) + 0,5 m de marge. Choix de conception (comme le bord + 0,3 m de F05), réglable ici.
M.CLEARANCE_M = 1.5 -- m
M.SOFT_M = 2.0 -- m, demi-largeur de la transition douce du maximum lissé (amorce sans cassure)
-- Au-delà, la ligne blanche n'est pas le long de la voie (posée en travers) : refus plutôt qu'une déformation absurde.
M.MAX_PUSH_M = 15 -- m, déplacement maximal d'un point (≈ largeur d'une piste)
M.MAX_CROSS_ANGLE_RAD = math.rad(45) -- rad, angle maximal entre pit_lane et la ligne blanche au franchissement
M.CHAIKIN_ITERS = 4 -- itérations de coupe des coins du guide (chaque sommet réparti sur 2⁴ petits sommets)
M.H_STEP_M = 0.1 -- m, pas d'échantillonnage de la ligne blanche pour majorer son écart au guide
M.EPS_M = 1e-6 -- m, distance en dessous de laquelle un point est sur la ligne
M.EPS_CROSS = 1e-12 -- m², produit vectoriel en dessous duquel deux segments sont parallèles (comme D08)

local function finite(v)
  return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge
end

-- Polyligne de travail : segments (longueur, direction unitaire), abscisses cumulées.
local function build(xs, zs)
  local W = { x = xs, z = zs, m = #xs, cum = { 0 }, len = {}, ux = {}, uz = {} }
  for k = 1, W.m - 1 do
    local dx, dz = xs[k + 1] - xs[k], zs[k + 1] - zs[k]
    local l = math.sqrt(dx * dx + dz * dz)
    W.len[k], W.ux[k], W.uz[k] = l, dx / l, dz / l
    W.cum[k + 1] = W.cum[k] + l
  end
  W.total = W.cum[W.m]
  return W
end

-- Ajoute (x, z) sauf s'il double le point précédent (segment nul).
local function push(xs, zs, x, z)
  local m = #xs
  if m == 0 or (x - xs[m]) ^ 2 + (z - zs[m]) ^ 2 > M.EPS_M * M.EPS_M then
    xs[m + 1], zs[m + 1] = x, z
  end
end

-- Polyligne lue dans ctx.game.whiteLines : points finis, doublons consécutifs retirés, au moins 2 points ; sinon nil.
local function polyline(list)
  if type(list) ~= 'table' then
    return nil
  end
  local xs, zs = {}, {}
  for _, q in ipairs(list) do
    if type(q) ~= 'table' or not finite(q.x) or not finite(q.z) then
      return nil
    end
    push(xs, zs, q.x, q.z)
  end
  if #xs < 2 then
    return nil
  end
  return build(xs, zs)
end

local function reversed(W)
  local xs, zs = {}, {}
  for k = W.m, 1, -1 do
    push(xs, zs, W.x[k], W.z[k])
  end
  return build(xs, zs)
end

-- Coupe des coins de Chaikin (variante ouverte : extrémités gardées) ; la courbe reste dans l'enveloppe convexe locale.
local function chaikin(W, iters)
  local xs, zs = W.x, W.z
  for _ = 1, iters do
    local m = #xs
    if m < 3 then
      break
    end
    local nx, nz = {}, {}
    push(nx, nz, xs[1], zs[1])
    for k = 1, m - 1 do
      local ax, az, bx, bz = xs[k], zs[k], xs[k + 1], zs[k + 1]
      if k > 1 then
        push(nx, nz, 0.75 * ax + 0.25 * bx, 0.75 * az + 0.25 * bz)
      end
      if k < m - 1 then
        push(nx, nz, 0.25 * ax + 0.75 * bx, 0.25 * az + 0.75 * bz)
      end
    end
    push(nx, nz, xs[m], zs[m])
    xs, zs = nx, nz
  end
  return build(xs, zs)
end

-- Normale unitaire (−uz, ux) du segment k ; son sens n'a pas d'importance : le côté stands est mesuré (sigma).
local function normal(W, k)
  return -W.uz[k], W.ux[k]
end

-- Projection horizontale de (x, z) sur la polyligne, prolongée par ses segments extrêmes seulement quand le point le
-- plus proche est une extrémité et que le point est au-delà. Renvoie u, le pied (fx, fz), la distance signée sd
-- (> 0 du côté de la normale au pied), cette normale (pseudo-normale, moyenne des deux segments, à un sommet) et la
-- distance à la polyligne elle-même (sans prolongement).
local function project(W, x, z)
  local bestD2, bk, bt = math.huge, 1, 0
  for k = 1, W.m - 1 do
    local ax, az, l = W.x[k], W.z[k], W.len[k]
    local t = ((x - ax) * W.ux[k] + (z - az) * W.uz[k]) / l
    local tc = math.max(0, math.min(1, t))
    local d2 = (x - ax - W.ux[k] * l * tc) ^ 2 + (z - az - W.uz[k] * l * tc) ^ 2
    if d2 < bestD2 then
      bestD2, bk, bt = d2, k, t
    end
  end
  local t = bt
  local nx, nz
  if (bk == 1 and t < 0) or (bk == W.m - 1 and t > 1) then
    nx, nz = normal(W, bk) -- prolongement
  else
    t = math.max(0, math.min(1, t))
    local v = (t == 0 and bk > 1) and bk or ((t == 1 and bk < W.m - 1) and bk + 1 or nil)
    if v then
      local ax, az = normal(W, v - 1)
      local bx, bz = normal(W, v)
      local sx, sz = ax + bx, az + bz
      local l = math.sqrt(sx * sx + sz * sz)
      if l > M.EPS_M then
        nx, nz = sx / l, sz / l
      else
        nx, nz = ax, az -- demi-tour de la polyligne
      end
    else
      nx, nz = normal(W, bk)
    end
  end
  local l = W.len[bk]
  local fx, fz = W.x[bk] + W.ux[bk] * l * t, W.z[bk] + W.uz[bk] * l * t
  local dist = math.sqrt((x - fx) ^ 2 + (z - fz) ^ 2)
  local sd = 0
  if dist > M.EPS_M then
    sd = ((x - fx) * nx + (z - fz) * nz) >= 0 and dist or -dist
  end
  return W.cum[bk] + t * l, fx, fz, sd, nx, nz, math.sqrt(bestD2)
end

-- Majorant de sup sur W de la distance à G (fonction 1-lipschitzienne le long de W : échantillons + demi-pas).
local function gap(W, G)
  local h = 0
  for k = 1, W.m - 1 do
    local steps = math.max(1, math.ceil(W.len[k] / M.H_STEP_M))
    for j = 0, steps do
      local s = W.len[k] * j / steps
      local _, _, _, _, _, _, d = project(G, W.x[k] + W.ux[k] * s, W.z[k] + W.uz[k] * s)
      h = math.max(h, d)
    end
  end
  return h + M.H_STEP_M / 2
end

-- Segments de pit_lane qui coupent la polyligne (même règle que D08 : segments parallèles exclus), par ordre.
local function crossings(L, W)
  local minX, maxX, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge
  for k = 1, W.m do
    minX, maxX = math.min(minX, W.x[k]), math.max(maxX, W.x[k])
    minZ, maxZ = math.min(minZ, W.z[k]), math.max(maxZ, W.z[k])
  end
  local out = {}
  for i = 0, L.n - 2 do
    local ax, _, az = L:pos(i)
    local bx, _, bz = L:pos(i + 1)
    if
      math.max(ax, bx) >= minX
      and math.min(ax, bx) <= maxX
      and math.max(az, bz) >= minZ
      and math.min(az, bz) <= maxZ
    then
      local rx, rz = bx - ax, bz - az
      for k = 1, W.m - 1 do
        local cx, cz = W.x[k], W.z[k]
        local qx, qz = W.x[k + 1] - cx, W.z[k + 1] - cz
        local den = rx * qz - rz * qx
        if math.abs(den) >= M.EPS_CROSS then
          local wx, wz = cx - ax, cz - az
          local t = (wx * qz - wz * qx) / den
          local u = (wx * rz - wz * rx) / den
          if t >= 0 and t <= 1 and u >= 0 and u <= 1 then
            out[#out + 1] = { i = i, k = k }
          end
        end
      end
    end
  end
  return out
end

-- Maximum lissé (C¹) de d et c : ≥ d et ≥ c, égal à d au-delà de c + SOFT_M, à c en deçà de c − SOFT_M.
local function pushDist(d, c)
  local h = M.SOFT_M
  if d >= c + h then
    return d
  elseif d <= c - h then
    return c
  end
  local e = c + h - d
  return d + e * e / (4 * h)
end

-- Vecteur unitaire du pied (fx, fz) vers le côté stands, sur la perpendiculaire passant par le point (x, z).
local function towardPits(x, z, fx, fz, sd, nx, nz, sigma)
  local dist = math.abs(sd)
  if dist > M.EPS_M then
    local k = sigma * sd > 0 and 1 or -1
    return k * (x - fx) / dist, k * (z - fz) / dist
  end
  return sigma * nx, sigma * nz
end

-- Franchissements d'une ligne blanche donnée dans un résultat de D08.
local function count(problems, which)
  local c = 0
  for _, p in ipairs(problems or {}) do
    if p.metrics and p.metrics.whiteLine == which then
      c = c + 1
    end
  end
  return c
end

local function lineOf(view, doc, closed)
  if view and view.doc == doc then
    return view
  end
  return geometry.line(doc, closed)
end

---Applique F08 à une copie du bundle.
---@param bundle table      -- { fast, pit, hints } ; jamais modifié
---@param problem table     -- problème D08 (metrics.whiteLine = 'entry' | 'exit')
---@param ctx table         -- contexte : ctx.game.whiteLines obligatoire ; ctx.pit réutilisée si elle correspond
---@param _intensity number? -- ignorée (voir l'en-tête)
---@return table? newBundle, table diffOrReason
function M.apply(bundle, problem, ctx, _intensity)
  if not bundle or not bundle.pit then
    return nil, { key = 'fix.F08.noPit' }
  end
  ctx = ctx or {}
  local wl = ctx.game and ctx.game.whiteLines
  if type(wl) ~= 'table' then
    return nil, { key = 'fix.F08.noWhiteLines' }
  end
  local which = problem and problem.metrics and problem.metrics.whiteLine
  if which ~= 'entry' and which ~= 'exit' then
    return nil, { key = 'fix.F08.badProblem' }
  end
  local W = polyline(wl[which])
  if not W then
    return nil, { key = 'fix.F08.noWhiteLines' }
  end
  local pit = lineOf(ctx.pit, bundle.pit, false)
  local n = pit.n
  local hits = crossings(pit, W)
  if #hits == 0 then
    return nil, { key = 'fix.F08.notCrossed' }
  end
  local first, last = hits[1], hits[#hits]

  -- Orientation de la ligne blanche et angle au premier franchissement.
  local ax, _, az = pit:pos(first.i)
  local bx, _, bz = pit:pos(first.i + 1)
  local sl = math.sqrt((bx - ax) ^ 2 + (bz - az) ^ 2)
  local cosA = ((bx - ax) * W.ux[first.k] + (bz - az) * W.uz[first.k]) / sl
  local angle = math.acos(math.min(1, math.abs(cosA)))
  if angle > M.MAX_CROSS_ANGLE_RAD then
    return nil, { key = 'fix.F08.across', params = { angle = angle, max = M.MAX_CROSS_ANGLE_RAD } }
  end
  if cosA < 0 then
    W = reversed(W)
  end
  -- Guide lissé et écart à tenir (voir l'en-tête).
  local G = chaikin(W, M.CHAIKIN_ITERS)
  local c = M.CLEARANCE_M + gap(W, G)

  -- Côté stands (voir l'en-tête).
  local sigma
  local from, to, step = first.i, 0, -1
  if which == 'entry' then
    from, to, step = last.i + 1, n - 1, 1
  end
  for i = from, to, step do
    local x, _, z = pit:pos(i)
    local _, _, _, sd = project(G, x, z)
    if sd ~= 0 then
      sigma = sd > 0 and 1 or -1
      break
    end
  end
  if not sigma then
    return nil, { key = 'fix.F08.unresolved' }
  end

  local R = M.RACCORD_MIN_M
  local moves, uOf, maxPush = {}, {}, 0
  -- Déplacement du point i ; vrai s'il bouge. Garde u pour le calcul de la place disponible.
  local function move(i)
    local x, _, z = pit:pos(i)
    local u, fx, fz, sd, nx, nz = project(G, x, z)
    uOf[i] = u
    local w = 1
    if u < 0 then
      w = edit.falloff(-u, R)
    elseif u > G.total then
      w = edit.falloff(u - G.total, R)
    end
    local d = sigma * sd
    if w <= 0 or d >= c + M.SOFT_M then
      return false
    end
    local sx, sz = towardPits(x, z, fx, fz, sd, nx, nz, sigma)
    local target = pushDist(d, c)
    local mx, mz = w * (fx + target * sx - x), w * (fz + target * sz - z)
    if mx == 0 and mz == 0 then
      return false
    end
    moves[i] = { mx, mz }
    maxPush = math.max(maxPush, math.sqrt(mx * mx + mz * mz))
    return true
  end

  for i = first.i + 1, last.i do
    move(i)
  end
  -- Extension de la plage en amont puis en aval, jusqu'au premier point immobile.
  local lo = first.i
  while lo >= 0 and move(lo) do
    lo = lo - 1
  end
  local hi = last.i + 1
  while hi <= n - 1 and move(hi) do
    hi = hi + 1
  end
  if lo < 0 or hi > n - 1 then
    -- Une extrémité de pit_lane devrait bouger : refus. Place disponible entre l'extrémité de la ligne blanche et
    -- celle de pit_lane, du côté concerné.
    local have = 0
    if lo < 0 then
      for i = first.i, 0, -1 do
        if uOf[i] <= 0 then
          have = pit.s[i]
          break
        end
      end
    else
      for i = last.i + 1, n - 1 do
        if uOf[i] >= G.total then
          have = pit.s[n - 1] - pit.s[i]
          break
        end
      end
    end
    if have < R then
      return nil, { key = 'fix.F08.noRoom', params = { need = R, have = have } }
    end
    return nil, { key = 'fix.F08.wouldMoveEnd' }
  end
  if maxPush > M.MAX_PUSH_M then
    return nil, { key = 'fix.F08.tooFar', params = { d = maxPush, max = M.MAX_PUSH_M } }
  end
  local i0, i1 = lo + 1, hi - 1

  local doc = spline.clone(bundle.pit)
  local p = doc.points
  for i = i0, i1 do
    local mv = moves[i]
    if mv then
      p[i].x, p[i].z = p[i].x + mv[1], p[i].z + mv[2]
    end
  end
  edit.refresh(doc, false, i0, i1, nil)

  local out = {}
  for k, v in pairs(bundle) do
    out[k] = v
  end
  out.pit = doc

  -- Contrôle final par D08 lui-même.
  local other = which == 'entry' and 'exit' or 'entry'
  local before = d08.check(bundle, { pit = pit, game = ctx.game })
  local after = d08.check(out, { pit = geometry.line(doc, false), game = ctx.game })
  if count(after, which) > 0 or count(after, other) > count(before, other) then
    return nil, { key = 'fix.F08.unresolved' }
  end

  return out,
    {
      files = { 'pit_lane' },
      sFrom = pit.s[i0],
      sTo = pit.s[i1],
      geometryChanged = true,
      pointCountChanged = false,
    }
end

return M
