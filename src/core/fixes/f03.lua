-- F03 Rééchantillonner (PDR §9) : points du passage D03 (ou de tout le tour pour le problème global) replacés à
-- abscisse constante ≈ STEP_M le long d'une spline de Catmull-Rom centripète passant par les points d'origine.
--
-- Morceaux : un passage est rééchantillonné entre deux points d'ancrage gardés tels quels (ses extrémités). Le point 0
-- n'est jamais déplacé (les consignes et zones DRS sont des fractions du tour comptées depuis lui) : un passage à
-- cheval sur la ligne de départ est traité en deux morceaux, de part et d'autre du point 0 ; tout le tour est un
-- morceau du point 0 au point 0. Dans un morceau de longueur L : m = max(1, arrondi(L / STEP_M)) segments égaux.
-- Si la ligne est ouverte au sens de D01, le segment de fermeture n'est jamais rééchantillonné (c'est le rôle de F01).
--
-- Champs des nouveaux points (PDR §5.1, V-03) :
--   x, y, z : spline centripète (3D) ;
--   speed, gas, brake, sideLeft, sideRight : interpolés linéairement entre les deux points d'origine encadrants ;
--   forward, radius, point.length, id : recalculés par edit.refresh (distances aux bords aussi, si ctx.edges) ;
--   tous les autres (obsoleteLatG, camber, direction, normale, length extra, tag, grade) : copiés du point d'origine
--   le plus proche, jamais inventés.
local ffi = require('ffi')
local spline = require('src/core/spline_io')
local edit = require('src/core/edit')
local platform = require('src/core/platform')
local d01 = require('src/core/diagnostics/d01')
local f04 = require('src/core/fixes/f04')

local M = {}
local F = spline.F

M.STEP_M = 2.5 -- m, abscisse constante visée (PDR §9)
M.ALPHA = 0.5 -- paramétrage centripète de Catmull-Rom
M.SUB = 16 -- sous-pas par segment d'origine pour mesurer la longueur de la spline
M.DT_MIN = 1e-6 -- écart de paramètre minimal (points confondus)
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

-- Champs interpolés linéairement ; les autres sont copiés du point le plus proche.
M.LERP_FIELDS = { F.speed, F.gas, F.brake, F.sideLeft, F.sideRight }

---Nouveau document de n points : mêmes champs que src (en-tête, grille d'origine, etc.), tableaux ffi neufs à zéro,
---alloués comme spline_io.clone. Les points et le bloc extra sont à remplir par l'appelant.
---@param src table
---@param n integer
---@return table
function M.alloc(src, n)
  local d = {}
  for k, v in pairs(src) do
    d[k] = v
  end
  d.n = n
  d.points = ffi.new('whk_ai_point[?]', math.max(n, 1))
  d.extra = ffi.new('whk_ai_extra[?]', math.max(n, 1))
  return d
end

---Le nombre de points est-il lisible par spline_io.read ?
---@param n integer
---@return boolean
function M.countOk(n)
  return n >= spline.MIN_POINTS and n <= spline.MAX_POINTS
end

-- Nœud centripète entre deux points : |b − a|^ALPHA (borné inférieurement : points confondus).
local function knot(a, b)
  local dx, dy, dz = b.x - a.x, b.y - a.y, b.z - a.z
  return math.max(M.DT_MIN, (dx * dx + dy * dy + dz * dz) ^ (M.ALPHA / 2))
end

-- Évaluation de Barry–Goldman avec nœuds précalculés (t0 = 0 < t1 < t2 < t3), u dans [0, 1] entre p1 et p2.
-- Code scalaire, sans table : appelé SUB fois par segment d'origine.
local function crEval(p0, p1, p2, p3, t1, t2, t3, u)
  local t = t1 + (t2 - t1) * u
  local w0, w1 = (t1 - t) / t1, t / t1
  local a1x, a1y, a1z = p0.x * w0 + p1.x * w1, p0.y * w0 + p1.y * w1, p0.z * w0 + p1.z * w1
  w0, w1 = (t2 - t) / (t2 - t1), (t - t1) / (t2 - t1)
  local a2x, a2y, a2z = p1.x * w0 + p2.x * w1, p1.y * w0 + p2.y * w1, p1.z * w0 + p2.z * w1
  w0, w1 = (t3 - t) / (t3 - t2), (t - t2) / (t3 - t2)
  local a3x, a3y, a3z = p2.x * w0 + p3.x * w1, p2.y * w0 + p3.y * w1, p2.z * w0 + p3.z * w1
  w0, w1 = (t2 - t) / t2, t / t2
  local b1x, b1y, b1z = a1x * w0 + a2x * w1, a1y * w0 + a2y * w1, a1z * w0 + a2z * w1
  w0, w1 = (t3 - t) / (t3 - t1), (t - t1) / (t3 - t1)
  local b2x, b2y, b2z = a2x * w0 + a3x * w1, a2y * w0 + a3y * w1, a2z * w0 + a3z * w1
  w0, w1 = (t2 - t) / (t2 - t1), (t - t1) / (t2 - t1)
  return b1x * w0 + b2x * w1, b1y * w0 + b2y * w1, b1z * w0 + b2z * w1
end

---Point de Catmull-Rom centripète (Barry–Goldman) entre p1 et p2, paramètre u dans [0, 1].
---@return number x, number y, number z
function M.catmullRom(p0, p1, p2, p3, u)
  local t1 = knot(p0, p1)
  local t2 = t1 + knot(p1, p2)
  return crEval(p0, p1, p2, p3, t1, t2, t2 + knot(p2, p3), u)
end

---Copie les champs extra du point d'origine le plus proche puis interpole linéairement LERP_FIELDS.
---@param dst ffi.cdata*  -- whk_ai_extra
---@param ea ffi.cdata*   -- extra du point d'origine encadrant en amont
---@param eb ffi.cdata*   -- en aval
---@param u number        -- fraction (abscisse) de a vers b
function M.fillExtra(dst, ea, eb, u)
  ffi.copy(dst, u < 0.5 and ea or eb, spline.EXTRA_SIZE)
  for _, f in ipairs(M.LERP_FIELDS) do
    dst.v[f] = ea.v[f] + (eb.v[f] - ea.v[f]) * u
  end
end

-- Rééchantillonne le morceau a → b (indices d'origine, b peut valoir n : retour au point 0) ; renvoie la liste des
-- nouveaux points intérieurs { x, y, z, j, u } (segment d'origine j, fraction d'abscisse u).
local function resamplePiece(src, n, open, a, b)
  local p = src.points
  local function ctrl(j)
    if open then
      return p[math.max(0, math.min(n - 1, j))]
    end
    return p[j % n]
  end
  -- Longueur de la spline par segment d'origine, mesurée sur SUB sous-pas.
  local segLen, segTab = {}, {}
  local total = 0
  local ops = 0
  local knots = {}
  for j = a, b - 1 do
    local c0, c1, c2, c3 = ctrl(j - 1), ctrl(j), ctrl(j + 1), ctrl(j + 2)
    local t1 = knot(c0, c1)
    local t2 = t1 + knot(c1, c2)
    local t3 = t2 + knot(c2, c3)
    knots[j] = { t1, t2, t3 }
    local tab = { 0 }
    local px, py, pz = c1.x, c1.y, c1.z
    local len = 0
    for q = 1, M.SUB do
      local x, y, z = crEval(c0, c1, c2, c3, t1, t2, t3, q / M.SUB)
      len = len + math.sqrt((x - px) ^ 2 + (y - py) ^ 2 + (z - pz) ^ 2)
      tab[q + 1] = len
      px, py, pz = x, y, z
    end
    segLen[j], segTab[j] = len, tab
    total = total + len
    ops = ops + 1
    if ops % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  local m = math.max(1, math.floor(total / M.STEP_M + 0.5))
  local step = total / m
  local out = {}
  local j, base = a, 0
  for q = 1, m - 1 do
    local target = q * step
    while j < b - 1 and base + segLen[j] < target do
      base = base + segLen[j]
      j = j + 1
    end
    local along = math.max(0, math.min(segLen[j], target - base))
    -- Paramètre de la spline par interpolation dans la table des sous-pas.
    local tab = segTab[j]
    local k = 1
    while k < M.SUB and tab[k + 1] < along do
      k = k + 1
    end
    local l0, l1 = tab[k], tab[k + 1]
    local frac = l1 > l0 and (along - l0) / (l1 - l0) or 0
    local uParam = (k - 1 + frac) / M.SUB
    local kn = knots[j]
    local x, y, z = crEval(ctrl(j - 1), ctrl(j), ctrl(j + 1), ctrl(j + 2), kn[1], kn[2], kn[3], uParam)
    out[#out + 1] = { x = x, y = y, z = z, j = j, u = segLen[j] > 0 and along / segLen[j] or 0 }
    if q % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  return out
end

---Applique F03 au problème p (D03) ; ne modifie jamais bundle.
---@param bundle table
---@param p table
---@param ctx table
---@param _intensity number?  -- sans effet : un pas constant n'a pas de demi-mesure
---@return table? newBundle, table diffOrReason
function M.apply(bundle, p, ctx, _intensity)
  if not bundle or not bundle.fast then
    return nil, { key = 'diag.common.noFast' }
  end
  if not f04.validWhere(p) then
    return nil, { key = 'fix.F04.noWindow' }
  end
  local src = bundle.fast
  local n = src.n
  local line = f04.lineOf(bundle, ctx)
  local open = d01.isOpen(line)
  local whole = f04.isWhole(line, p.where)
  local idx = whole and {} or f04.indices(line, p.where, 0)
  if not whole and #idx < 2 then
    return nil, { key = 'fix.F04.noWindow' }
  end
  if not whole and #idx >= n then
    whole = true
  end

  -- Morceaux { a, b } (b = n : retour au point 0), triés par a, sans chevauchement.
  local pieces = {}
  if whole then
    pieces[1] = { a = 0, b = open and n - 1 or n }
  else
    local a, b = idx[1], idx[#idx]
    if a < b then
      pieces[1] = { a = a, b = b }
    else
      -- À cheval sur la ligne de départ : le point 0 sépare deux morceaux.
      if b > 0 then
        pieces[#pieces + 1] = { a = 0, b = b }
      end
      pieces[#pieces + 1] = { a = a, b = open and n - 1 or n }
    end
  end

  -- Nouveaux points de chaque morceau, puis taille du document.
  local newN = n
  for _, pc in ipairs(pieces) do
    if pc.b - pc.a >= 1 then
      pc.pts = resamplePiece(src, n, open, pc.a, pc.b)
      newN = newN - (pc.b - pc.a - 1) + #pc.pts
    else
      pc.pts = {}
    end
  end
  if not M.countOk(newN) then
    return nil, { key = 'fix.F03.pointCount', params = { n = newN, min = spline.MIN_POINTS, max = spline.MAX_POINTS } }
  end

  -- Assemblage : points d'origine hors morceaux copiés octet pour octet, nouveaux points à leur place.
  local doc = M.alloc(src, newN)
  local sp, se, dp, de = src.points, src.extra, doc.points, doc.extra
  local o = 0
  local i = 0
  local ranges = {}
  for _, pc in ipairs(pieces) do
    while i <= pc.a and i < n do
      dp[o], de[o] = sp[i], se[i]
      o, i = o + 1, i + 1
    end
    local first = o
    for _, q in ipairs(pc.pts) do
      local pt = dp[o]
      pt.x, pt.y, pt.z = q.x, q.y, q.z
      M.fillExtra(de[o], se[q.j % n], se[(q.j + 1) % n], q.u)
      o = o + 1
    end
    ranges[#ranges + 1] = { first = first, last = o - 1, anchor = first - 1 }
    i = pc.b
  end
  while i < n do
    dp[o], de[o] = sp[i], se[i]
    o, i = o + 1, i + 1
  end
  assert(o == newN, 'F03 : assemblage incohérent')

  -- Champs dérivés : nouveaux points (bords compris) ; ancres : forward et radius seulement.
  local edges = ctx and ctx.edges or nil
  for _, r in ipairs(ranges) do
    if r.last >= r.first then
      edit.refresh(doc, true, r.first, r.last, edges)
    else
      edit.refresh(doc, true, r.anchor, r.anchor, nil)
    end
  end

  if whole then
    return f04.finish(bundle, doc, 0, line.total)
  end
  -- refresh recalcule forward et radius jusqu'au point qui précède et à celui qui suit chaque morceau.
  local sFrom, sTo = f04.span(line, idx)
  return f04.finish(bundle, doc, sFrom, sTo)
end

return M
