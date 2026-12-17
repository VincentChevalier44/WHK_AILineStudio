-- F01 Fermer la ligne (PDR §9) : les BLEND_M derniers mètres de fast_lane sont remplacés par un raccord de Hermite
-- cubique (3D) qui rejoint le point 0, tangent à la ligne aux deux bouts, points espacés au pas médian de la ligne ;
-- le dernier point est à un pas du premier.
--
-- Étapes :
--   1. Dépassement : si la ligne finit au-delà du point 0 (le point 0 est derrière les derniers points dans le sens
--      de marche), cette queue est retirée, sur MAX_GAP_M au plus.
--   2. Départ du raccord : dernier point k tel que la ligne fait encore au moins BLEND_M jusqu'à la fin retenue.
--   3. Hermite de P_k (tangente de la ligne en k) à P_0 (tangente de la ligne en 0), tangentes de norme |P_0 − P_k| ;
--      longueur L mesurée sur HERMITE_SAMPLES pas ; m = max(1, arrondi(L / pas)) segments égaux.
-- Le point 0 et les points 0…k ne bougent pas. Écart (après dépassement) au-delà de MAX_GAP_M : refus. Un raccord
-- cubique ne suit pas une piste sur une telle distance ; la ligne est à réenregistrer.
-- Champs des nouveaux points : comme F03 (speed, gas, brake, sideLeft, sideRight interpolés entre P_k et P_0 ;
-- forward, radius, point.length, id recalculés ; les autres copiés du point d'origine le plus proche).
local spline = require('src/core/spline_io')
local edit = require('src/core/edit')
local platform = require('src/core/platform')
local d01 = require('src/core/diagnostics/d01')
local d03 = require('src/core/diagnostics/d03')
local f03 = require('src/core/fixes/f03')
local f04 = require('src/core/fixes/f04')

local M = {}

M.BLEND_M = 20 -- m, longueur de ligne remplacée avant la fin (PDR §9)
M.MAX_GAP_M = 100 -- m, écart ou dépassement au-delà duquel la ligne n'est pas refermée (5 × BLEND_M, sûreté)
M.HERMITE_SAMPLES = 512 -- pas de mesure de la longueur du raccord
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

-- Pas médian de la ligne (segment de fermeture exclu), borné à d03.SEG_MAX_M pour que le raccord soit conforme.
local function medianStep(line)
  local seg = {}
  for i = 0, line.n - 2 do
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
    seg[#seg + 1] = line:dist(i, i + 1)
  end
  table.sort(seg)
  local h = seg[math.floor((#seg + 1) / 2)]
  return math.min(h, d03.SEG_MAX_M)
end

-- Tangente unitaire 3D de i0 vers i1.
local function dir(p, i0, i1)
  local a, b = p[i0], p[i1]
  local dx, dy, dz = b.x - a.x, b.y - a.y, b.z - a.z
  local l = math.sqrt(dx * dx + dy * dy + dz * dz)
  if l < 1e-9 then
    return nil
  end
  return dx / l, dy / l, dz / l
end

-- Point de Hermite cubique, paramètre u dans [0, 1].
local function hermite(P0, T0, P1, T1, u)
  local u2, u3 = u * u, u * u * u
  local h00, h10 = 2 * u3 - 3 * u2 + 1, u3 - 2 * u2 + u
  local h01, h11 = -2 * u3 + 3 * u2, u3 - u2
  return h00 * P0[1] + h10 * T0[1] + h01 * P1[1] + h11 * T1[1],
    h00 * P0[2] + h10 * T0[2] + h01 * P1[2] + h11 * T1[2],
    h00 * P0[3] + h10 * T0[3] + h01 * P1[3] + h11 * T1[3]
end

---Applique F01 au problème p (D01) ; ne modifie jamais bundle.
---@param bundle table
---@param _p table  -- problème D01 (la mesure est refaite sur la ligne)
---@param ctx table
---@param _intensity number?  -- sans effet : une ligne est fermée ou ne l'est pas
---@return table? newBundle, table diffOrReason
function M.apply(bundle, _p, ctx, _intensity)
  if not bundle or not bundle.fast then
    return nil, { key = 'diag.common.noFast' }
  end
  local src = bundle.fast
  local n = src.n
  local line = f04.lineOf(bundle, ctx)
  if not d01.isOpen(line) then
    return nil, { key = 'fix.F01.notOpen' }
  end
  local sp = src.points
  local sEnd = line.s[n - 1]

  -- 1. Queue au-delà du point 0 : retirée (MAX_GAP_M au plus).
  local e = n - 1
  while true do
    local tx, _, tz = dir(sp, e - 1, e)
    local ahead = tx and ((sp[0].x - sp[e].x) * tx + (sp[0].z - sp[e].z) * tz) > 0
    if ahead then
      break
    end
    if e <= 2 or sEnd - line.s[e - 1] > M.MAX_GAP_M then
      return nil, { key = 'fix.F01.tooFar', params = { gap = d01.gap(line), max = M.MAX_GAP_M } }
    end
    e = e - 1
  end
  local gap = line:dist(e, 0)
  if gap > M.MAX_GAP_M then
    return nil, { key = 'fix.F01.tooFar', params = { gap = gap, max = M.MAX_GAP_M } }
  end

  -- 2. Départ du raccord.
  local k = e
  while k > 1 and line.s[e] - line.s[k] < M.BLEND_M do
    k = k - 1
  end
  local h = medianStep(line)

  -- 3. Raccord de Hermite de P_k à P_0.
  local P0 = { sp[k].x, sp[k].y, sp[k].z }
  local P1 = { sp[0].x, sp[0].y, sp[0].z }
  local chord = math.sqrt((P1[1] - P0[1]) ^ 2 + (P1[2] - P0[2]) ^ 2 + (P1[3] - P0[3]) ^ 2)
  local ax, ay, az = dir(sp, k - 1, k + 1)
  local bx, by, bz = dir(sp, 0, 1)
  if not ax or not bx then
    return nil, { key = 'fix.F01.tooFar', params = { gap = gap, max = M.MAX_GAP_M } }
  end
  local T0 = { ax * chord, ay * chord, az * chord }
  local T1 = { bx * chord, by * chord, bz * chord }
  local S = M.HERMITE_SAMPLES
  local tab = { 0 }
  local px, py, pz = P0[1], P0[2], P0[3]
  for q = 1, S do
    local x, y, z = hermite(P0, T0, P1, T1, q / S)
    tab[q + 1] = tab[q] + math.sqrt((x - px) ^ 2 + (y - py) ^ 2 + (z - pz) ^ 2)
    px, py, pz = x, y, z
  end
  local L = tab[S + 1]
  local m = math.max(1, math.floor(L / h + 0.5))
  local newN = k + m
  if not f03.countOk(newN) then
    return nil, { key = 'fix.F03.pointCount', params = { n = newN, min = spline.MIN_POINTS, max = spline.MAX_POINTS } }
  end

  -- Points d'origine candidats au « plus proche » : de k à la fin, et le début de la ligne sur BLEND_M.
  local cand = {}
  for i = k, n - 1 do
    cand[#cand + 1] = i
  end
  local c = 0
  while c < n - 1 and line.s[c] <= M.BLEND_M do
    cand[#cand + 1] = c
    c = c + 1
  end

  local doc = f03.alloc(src, newN)
  local dp, de, se = doc.points, doc.extra, src.extra
  for i = 0, k do
    dp[i], de[i] = sp[i], se[i]
  end
  local j = 1
  for q = 1, m - 1 do
    local target = q * L / m
    while j < S and tab[j + 1] < target do
      j = j + 1
    end
    local l0, l1 = tab[j], tab[j + 1]
    local u = (j - 1 + (l1 > l0 and (target - l0) / (l1 - l0) or 0)) / S
    local x, y, z = hermite(P0, T0, P1, T1, u)
    local o = k + q
    dp[o].x, dp[o].y, dp[o].z = x, y, z
    local best, bestD = cand[1], math.huge
    for _, ci in ipairs(cand) do
      local cp = sp[ci]
      local d2 = (cp.x - x) ^ 2 + (cp.y - y) ^ 2 + (cp.z - z) ^ 2
      if d2 < bestD then
        best, bestD = ci, d2
      end
    end
    -- Champs non confirmés : point d'origine le plus proche ; vitesse, commandes et bords : de P_k vers P_0.
    de[o] = se[best]
    local ev, ea, eb = de[o].v, se[k].v, se[0].v
    for _, f in ipairs(f03.LERP_FIELDS) do
      ev[f] = ea[f] + (eb[f] - ea[f]) * q / m
    end
  end

  -- Champs dérivés des nouveaux points (distances aux bords comprises) ; forward et radius de P_k et du point 0.
  if m > 1 then
    edit.refresh(doc, true, k + 1, newN - 1, ctx and ctx.edges or nil)
  else
    edit.refresh(doc, true, k, k, nil)
  end
  -- Fenêtre touchée : du point qui précède P_k (refresh) jusqu'au point 0 (forward et radius).
  return f04.finish(bundle, doc, line.s[math.max(0, k - 1)], 0)
end

return M
