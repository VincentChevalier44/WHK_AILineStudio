-- Trajectoire idéale : ligne la moins courbée entre les bords, puis réglage fin au temps au tour.
--
-- Portage adapté du calcul de « Make ideal line » de Track Line Editor 1.1.0 (src/Core/IdealLine.cs), par Rhino67,
-- publié sous licence MIT. Notice d'origine, reproduite telle quelle :
--
--   Copyright (c) 2026 Rhino67
--
--   Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
--   documentation files (the "Software"), to deal in the Software without restriction, including without limitation
--   the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and
--   to permit persons to whom the Software is furnished to do so, subject to the following conditions:
--
--   The above copyright notice and this permission notice shall be included in all copies or substantial portions
--   of the Software.
--
--   THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED
--   TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
--   THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF
--   CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
--   DEALINGS IN THE SOFTWARE.
--
-- Ce qui est repris : le problème de courbure minimale avec bornes (point intérieur, systèmes à cinq bandes), la
-- coupure d'une boucle sur sa partie la plus droite avec recouvrement et reprise de la jointure, les deux règles
-- « ligne droite tenue droite » (avec plus court chemin) et « ligne plus droite au freinage fort », le milieu de
-- piste lissé, et le réglage fin par points de contrôle de plus en plus serrés.
--
-- Ce qui change chez WHK :
--   * pas de rééchantillonnage : les inconnues sont les décalages latéraux de NOS points, le long de leur normale.
--     Le nombre et l'ordre des points restent ceux du fichier, donc ai_hints.ini et les zones DRS restent calés ;
--   * les termes sont remis à l'échelle du pas de 2 m du solveur d'origine (le pas de nos lignes varie) ;
--   * une ligne ouverte (point à point) est résolue ouverte, extrémités tenues : jamais refermée ;
--   * le temps au tour est celui de notre modèle (src/core/speed_model : catégorie et calibrage du test en piste),
--     pas la voiture du programme d'origine ; l'évaluation d'un essai est locale, sur la portée maximale où une
--     vitesse peut changer dans ce modèle (de 0 au plafond en accélération ou en freinage), donc exacte ;
--   * le résultat reste soumis à toutes les protections de course_tools.ideal (bords mesurés, surfaces interdites,
--     cassures, sorties de piste).
local ffi = require('ffi')
local speed = require('src/core/speed_model')
local platform = require('src/core/platform')

local M = {}

-- Constantes reprises de IdealLine.cs (version d'origine entre parenthèses).
M.REF_SPACING_M = 2.0 -- m : pas du solveur d'origine (H) ; nos termes sont ramenés à ce pas
M.CENTER_SMOOTH_M = 6 -- m : demi-fenêtre de lissage du milieu de piste (0.10.0, « about 12 m »)
M.STRAIGHTEN_SMOOTH_M = 40 -- m : demi-fenêtre du lissage du milieu sur les parties presque droites (1.0.8)
M.STRAIGHTEN_CURV_M = 20 -- m : demi-base de la courbure qui décide ce lissage (1.0.8, w/2 points de 2 m)
M.STRAIGHTEN_FROM_R_M = 250 -- m : rayon où ce lissage commence (1.0.8)
M.STRAIGHTEN_FULL_R_M = 400 -- m : rayon où il est complet (1.0.8)
M.STRAIGHT_CURV_M = 8 -- m : demi-base de la courbure du milieu pour trouver les lignes droites (1.0.0, w = 4)
M.STRAIGHT_RADIUS_M = 800 -- m : au-delà, la route est droite (1.0.0)
M.STRAIGHT_MIN_M = 75 -- m : longueur minimale d'une ligne droite tenue droite (1.0.7)
M.STRAIGHT_WEIGHT = 40 -- coût de la flexion par rapport à la route sur une ligne droite (1.0.0)
M.STRAIGHT_EASE_M = 8 -- m : montée du poids depuis chaque bout de la ligne droite (1.0.0)
M.HUG_WEIGHT = 0.01 -- poids du plus court chemin sur les lignes droites (1.0.7)
M.BRAKE_DECEL = 6 -- m/s² : freinage fort (1.0.3)
M.BRAKE_MIN_M = 20 -- m : longueur minimale d'un freinage fort (1.0.3)
M.BRAKE_SHARE = 0.65 -- part du freinage où la flexion coûte plus (1.0.3)
M.BRAKE_WEIGHT = 4 -- coût de la flexion dans cette part (1.0.3)
M.BRAKE_EASE_M = 6 -- m : montée et descente de ce poids (1.0.3, 3 points de 2 m)
M.CUT_CURV_M = 4 -- m : demi-base de la courbure qui choisit la coupure d'une boucle (Curvature w = 2)
M.CUT_HALF_M = 20 -- m : demi-fenêtre où la coupure cherche la partie la plus droite (± 10 points)
M.OVERLAP_M = 400 -- m : recouvrement de chaque côté de la coupure (200 points de 2 m)
M.SEAM_MIN_M = 60 -- m : demi-tronçon minimal résolu de nouveau autour de la coupure (30 points de 2 m)
M.SEAM_SHARE = 0.25 -- part du tour résolue de nouveau autour de la coupure, si plus grande (m / 4)
M.MU_START = 1 -- poids initial de la barrière du point intérieur
M.MU_END = 1e-9 -- poids final
M.MU_FACTOR = 0.2 -- réduction du poids à chaque palier
M.NEWTON_MAX = 8 -- pas de Newton par palier
M.LINE_SEARCH_MAX = 30 -- divisions du pas par deux au plus
M.NEWTON_TOL_M = 1e-6 -- m : arrêt d'un palier quand le plus grand déplacement est plus petit
M.REGUL = 1e-6 -- régularisation de la diagonale
M.REFINE_SPANS_M = { 64, 32, 16, 8 } -- m : écart des points de contrôle du réglage fin (1.0.3)
M.REFINE_STEPS_LONG_M = { 4, 2, 1, 0.5 } -- m : pas d'essai pour des écarts de 32 m et plus (1.0.3)
M.REFINE_STEPS_SHORT_M = { 1, 0.5, 0.25, 0.12 } -- m : pas d'essai pour les écarts plus courts (1.0.3)
M.REFINE_LONG_SPAN_M = 32 -- m : écart à partir duquel les pas longs servent
M.REFINE_SWEEPS = 3 -- passages au plus par pas d'essai
M.REFINE_GAIN_S = 1e-4 -- s : gain minimal pour garder un essai
M.REFINE_MIN_CONTROLS = 8 -- points de contrôle au moins

local function buf(n) return ffi.new('double[?]', math.max(1, n)) end
local function clamp(v, a, b) return math.max(a, math.min(b, v)) end
local function round(v) return math.floor(v + 0.5) end

-- Courbure (1/m, valeur absolue) du cercle passant par a, i, c.
local function curv3(x, z, a, i, c)
  local ax, az, bx, bz = x[i] - x[a], z[i] - z[a], x[c] - x[i], z[c] - z[i]
  local cx, cz = x[c] - x[a], z[c] - z[a]
  local d = math.sqrt((ax * ax + az * az) * (bx * bx + bz * bz) * (cx * cx + cz * cz))
  if d < 1e-12 then return 0 end
  return math.abs(2 * (ax * bz - az * bx) / d)
end

-- Courbure au point i, mesurée entre les points i - k et i + k.
local function curvAt(x, z, n, closed, i, k)
  local a, c = i - k, i + k
  if closed then
    a, c = a % n, c % n
  else
    a, c = math.max(0, a), math.min(n - 1, c)
  end
  if a == i or c == i then return 0 end
  return curv3(x, z, a, i, c)
end

-- Moyenne glissante de positions sur ± k points.
local function boxSmooth(x, z, n, closed, k, ox, oz)
  for i = 0, n - 1 do
    local sx, sz, c = 0, 0, 0
    for t = -k, k do
      local j = i + t
      if closed then
        j = j % n
        sx, sz, c = sx + x[j], sz + z[j], c + 1
      elseif j >= 0 and j < n then
        sx, sz, c = sx + x[j], sz + z[j], c + 1
      end
    end
    ox[i], oz[i] = sx / c, sz / c
    if i % 2048 == 0 then platform.yield() end
  end
end

-- Distance le long de la ligne de i à j (sens de marche, en faisant le tour sur une boucle).
local function along(P, i, j)
  local d = P.s[j] - P.s[i]
  if P.closed and d < 0 then d = d + P.total end
  return d
end

-- Suites de points consécutifs où flag est vrai : fn(i0, i1) pour chacune (une boucle peut commencer dans une suite).
local function runs(P, flag, fn)
  local n = P.n
  local start = 0
  if P.closed then
    while start < n and flag[start] do start = start + 1 end
    if start == n then return false end
  end
  local t = 0
  local count = n
  while t < count do
    local i = (start + t) % n
    if flag[i] then
      local len = 0
      while t + len < count and flag[(start + t + len) % n] do len = len + 1 end
      fn(i, (start + t + len - 1) % n, len)
      t = t + len
    else
      t = t + 1
    end
  end
  return true
end

---Milieu de piste lissé, ramené sur la normale de chaque point : décalage c[i] par rapport au point (m).
local function reference(P)
  local n, h = P.n, P.h
  local mx, mz, sx, sz, tx, tz = buf(n), buf(n), buf(n), buf(n), buf(n), buf(n)
  for i = 0, n - 1 do
    local mid = (P.lo[i] + P.hi[i]) * 0.5
    mx[i], mz[i] = P.x[i] + P.nx[i] * mid, P.z[i] + P.nz[i] * mid
  end
  boxSmooth(mx, mz, n, P.closed, math.max(1, round(M.CENTER_SMOOTH_M / h)), sx, sz)
  boxSmooth(sx, sz, n, P.closed, math.max(1, round(M.STRAIGHTEN_SMOOTH_M / h)), tx, tz)
  -- 1.0.8 : là où le milieu très lissé est presque droit, il remplace le milieu, pour que les élargissements
  -- (entrée et sortie des stands) ne cassent plus la référence des lignes droites.
  local kc = math.max(1, round(M.STRAIGHTEN_CURV_M / h))
  local kFrom, kFull = 1 / M.STRAIGHTEN_FROM_R_M, 1 / M.STRAIGHTEN_FULL_R_M
  local c = buf(n)
  for i = 0, n - 1 do
    local b = clamp((kFrom - curvAt(tx, tz, n, P.closed, i, kc)) / (kFrom - kFull), 0, 1)
    local rx, rz = sx[i] + b * (tx[i] - sx[i]), sz[i] + b * (tz[i] - sz[i])
    c[i] = (rx - P.x[i]) * P.nx[i] + (rz - P.z[i]) * P.nz[i]
    if i % 2048 == 0 then platform.yield() end
  end
  return c
end

-- Poids des lignes droites (1.0.0, 1.0.7) : STRAIGHT_WEIGHT là où la référence a un rayon de plus de
-- STRAIGHT_RADIUS_M sur au moins STRAIGHT_MIN_M, monté sur STRAIGHT_EASE_M depuis chaque bout ; 1 ailleurs.
local function straightWeights(P)
  local n = P.n
  local k = math.max(1, round(M.STRAIGHT_CURV_M / P.h))
  local flat, w = {}, buf(n)
  for i = 0, n - 1 do
    w[i] = 1
    flat[i] = curvAt(P.rx, P.rz, n, P.closed, i, k) < 1 / M.STRAIGHT_RADIUS_M
  end
  local any = runs(P, flat, function(i0, i1, len)
    if along(P, i0, i1) + P.h < M.STRAIGHT_MIN_M then return end
    for q = 0, len - 1 do
      local i = (i0 + q) % n
      local edge = math.min(along(P, i0, i), along(P, i, i1))
      w[i] = 1 + (M.STRAIGHT_WEIGHT - 1) * clamp(edge / M.STRAIGHT_EASE_M, 0, 1)
    end
  end)
  if P.closed and not any then return w end -- tout est droit : rien à pondérer
  return w
end

-- Profil de vitesse de notre modèle sur la suite de points (x, z)[0..cnt-1].
-- Boucle : deux passes comme speed_model.envelope. Suite ouverte : vIn2 et vOut2 (m²/s²) bornent les bouts.
-- Rend le temps (s) ; v reçoit les vitesses (m/s), ds les longueurs des segments.
local function profileSeq(S, x, z, cnt, closed, vIn2, vOut2)
  local ds, kr, ks, v = S.ds, S.kr, S.ks, S.v
  local last = closed and cnt or cnt - 1
  for i = 0, cnt - 1 do
    if i < last then
      local j = (i + 1) % cnt
      local dx, dz = x[j] - x[i], z[j] - z[i]
      ds[i] = math.sqrt(dx * dx + dz * dz)
    else
      ds[i] = 0
    end
    if closed or (i > 0 and i < cnt - 1) then
      kr[i] = curv3(x, z, (i - 1) % cnt, i, (i + 1) % cnt)
    else
      kr[i] = 0
    end
  end
  -- Courbure moyennée sur ± CURV_SMOOTH_M, comme speed_model (sinon le bruit des points ferait chuter v).
  local k = S.smoothK
  for i = 0, cnt - 1 do
    local sum, len = 0, 0
    for t = -k, k do
      local j = i + t
      if closed then j = j % cnt end
      if j >= 0 and j < cnt then
        local w = ds[j] > 0 and ds[j] or 1e-3
        sum, len = sum + kr[j] * w, len + w
      end
    end
    ks[i] = len > 0 and sum / len or 0
  end
  local p = S.params
  local cap2 = speed.V_CAP_MS * speed.V_CAP_MS
  for i = 0, cnt - 1 do
    local r = ks[i] > 1e-9 and math.max(speed.MIN_RADIUS_M, 1 / ks[i]) or math.huge
    v[i] = math.min(cap2, p.aLat * r)
  end
  if not closed then
    if vIn2 then v[0] = math.min(v[0], vIn2) end
    if vOut2 then v[cnt - 1] = math.min(v[cnt - 1], vOut2) end
  end
  local laps = closed and 2 or 1
  for _ = 1, laps do
    for j = 0, last - 1 do
      local i, ni = j % cnt, (j + 1) % cnt
      local lim = v[i] + 2 * p.aLong * ds[i]
      if v[ni] > lim then v[ni] = lim end
    end
  end
  for _ = 1, laps do
    for j = last - 1, 0, -1 do
      local i, ni = j % cnt, (j + 1) % cnt
      local lim = v[ni] + 2 * p.dMax * ds[i]
      if v[i] > lim then v[i] = lim end
    end
  end
  local time = 0
  for i = 0, cnt - 1 do v[i] = math.sqrt(v[i]) end
  for j = 0, last - 1 do
    local vm = (v[j] + v[(j + 1) % cnt]) * 0.5
    if vm > 0.1 then time = time + ds[j] / vm end
  end
  return time
end

local function scratch(cnt, params, h)
  return { ds = buf(cnt), kr = buf(cnt), ks = buf(cnt), v = buf(cnt), params = params,
    smoothK = math.max(1, round(speed.CURV_SMOOTH_M / math.max(h, 1e-3))) }
end

-- Poids du freinage fort (1.0.3) : sur les BRAKE_SHARE premiers pour cent de chaque freinage de plus de
-- BRAKE_DECEL sur au moins BRAKE_MIN_M, la flexion coûte BRAKE_WEIGHT fois plus (monté sur BRAKE_EASE_M).
local function brakeWeights(P, a)
  local n = P.n
  local x, z = buf(n), buf(n)
  for i = 0, n - 1 do
    x[i], z[i] = P.rx[i] + P.nx[i] * a[i], P.rz[i] + P.nz[i] * a[i]
  end
  local S = scratch(n, P.params, P.h)
  profileSeq(S, x, z, n, P.closed)
  local br, w = {}, buf(n)
  local any = false
  for i = 0, n - 1 do
    w[i] = 1
    local j = (i + 1) % n
    br[i] = (P.closed or i < n - 1) and S.ds[i] > 1e-6
      and (S.v[i] * S.v[i] - S.v[j] * S.v[j]) / (2 * S.ds[i]) > M.BRAKE_DECEL
  end
  runs(P, br, function(i0, i1, len)
    local total = along(P, i0, i1) + P.h
    if total < M.BRAKE_MIN_M then return end
    local keep = total * M.BRAKE_SHARE
    for q = 0, len - 1 do
      local i = (i0 + q) % n
      local d = along(P, i0, i)
      if d < keep then
        local ease = clamp(math.min(d, keep - d) / M.BRAKE_EASE_M, 0, 1)
        w[i] = 1 + (M.BRAKE_WEIGHT - 1) * ease
        any = true
      end
    end
  end)
  return any and w or nil
end

-- Résolution de A d = b, A symétrique définie positive à cinq bandes (diagonale a0, bandes a1 et a2), LDLᵀ.
local function solvePenta(W, N)
  local a0, a1, a2, b, D, l1, l2, y, x = W.a0, W.a1, W.a2, W.rhs, W.D, W.l1, W.l2, W.y, W.dx
  for i = 0, N - 1 do
    l2[i] = i >= 2 and a2[i - 2] / D[i - 2] or 0
    l1[i] = i >= 1 and (a1[i - 1] - (i >= 2 and l2[i] * l1[i - 1] * D[i - 2] or 0)) / D[i - 1] or 0
    local d = a0[i] - (i >= 1 and l1[i] * l1[i] * D[i - 1] or 0) - (i >= 2 and l2[i] * l2[i] * D[i - 2] or 0)
    D[i] = d < 1e-12 and 1e-12 or d
  end
  for i = 0, N - 1 do
    y[i] = b[i] - (i >= 1 and l1[i] * y[i - 1] or 0) - (i >= 2 and l2[i] * y[i - 2] or 0)
  end
  for i = N - 1, 0, -1 do
    x[i] = y[i] / D[i] - (i + 1 < N and l1[i + 1] * x[i + 1] or 0) - (i + 2 < N and l2[i + 2] * x[i + 2] or 0)
  end
end

-- (H x)[u] pour la matrice à cinq bandes (d0, d1, d2).
local function hx(W, x, u, N)
  local h = W.d0[u] * x[u]
  if u >= 1 then h = h + W.d1[u - 1] * x[u - 1] end
  if u >= 2 then h = h + W.d2[u - 2] * x[u - 2] end
  if u + 1 < N then h = h + W.d1[u] * x[u + 1] end
  if u + 2 < N then h = h + W.d2[u] * x[u + 2] end
  return h
end

-- min ½ xᵀHx + gᵀx avec L ≤ x ≤ U, par point intérieur (barrière logarithmique, Newton à cinq bandes).
local function solveBox(W, N)
  local L, U, x, xn, g = W.L, W.U, W.x, W.xn, W.g
  local fixed = W.fixed
  for u = 0, N - 1 do
    fixed[u] = U[u] - L[u] < 1e-6
    x[u] = (L[u] + U[u]) * 0.5
  end
  local function obj(v, mu)
    local o = 0
    for u = 0, N - 1 do
      o = o + 0.5 * v[u] * hx(W, v, u, N) + g[u] * v[u]
      if not fixed[u] then
        local a, c = v[u] - L[u], U[u] - v[u]
        if a <= 0 or c <= 0 then return math.huge end
        o = o - mu * (math.log(a) + math.log(c))
      end
    end
    return o
  end
  local mu = M.MU_START
  while mu > M.MU_END do
    for _ = 1, M.NEWTON_MAX do
      for u = 0, N - 1 do
        local gr, dd = hx(W, x, u, N) + g[u], W.d0[u]
        if not fixed[u] then
          local a, c = x[u] - L[u], U[u] - x[u]
          gr = gr - mu / a + mu / c
          dd = dd + mu / (a * a) + mu / (c * c)
        end
        W.a0[u], W.a1[u], W.a2[u], W.rhs[u] = dd, W.d1[u], W.d2[u], -gr
      end
      -- Les points tenus ne bougent pas : lignes identité.
      for u = 0, N - 1 do
        if fixed[u] then
          W.a0[u], W.rhs[u], W.a1[u], W.a2[u] = 1, 0, 0, 0
          if u >= 1 then W.a1[u - 1] = 0 end
          if u >= 2 then W.a2[u - 2] = 0 end
        end
      end
      solvePenta(W, N)
      local dx = W.dx
      local step, maxAbs = 1, 0
      for u = 0, N - 1 do
        if not fixed[u] then
          maxAbs = math.max(maxAbs, math.abs(dx[u]))
          if dx[u] > 0 then step = math.min(step, 0.99 * (U[u] - x[u]) / dx[u])
          elseif dx[u] < 0 then step = math.min(step, 0.99 * (L[u] - x[u]) / dx[u]) end
        end
      end
      local f0 = obj(x, mu)
      for _ = 1, M.LINE_SEARCH_MAX do
        for u = 0, N - 1 do xn[u] = fixed[u] and x[u] or x[u] + step * dx[u] end
        if obj(xn, mu) <= f0 then break end
        step = step * 0.5
        platform.yield()
      end
      for u = 0, N - 1 do x[u] = xn[u] end
      platform.yield()
      if maxAbs * step < M.NEWTON_TOL_M then break end
    end
    mu = mu * M.MU_FACTOR
  end
  for u = 0, N - 1 do x[u] = clamp(x[u], L[u], U[u]) end
  return x
end

local function workspace(N)
  local W = { fixed = {} }
  local names = { 'd0', 'd1', 'd2', 'g', 'L', 'U', 'x', 'xn', 'a0', 'a1', 'a2', 'rhs', 'D', 'l1', 'l2', 'y', 'dx' }
  for _, k in ipairs(names) do
    W[k] = buf(N)
  end
  return W
end

-- Décalages a (par rapport à la référence) les moins courbés pour les points idx[0..N-1], pris dans l'ordre comme
-- un tronçon ouvert ; fix[u] (s'il existe) tient le point u. weight : lignes droites ; bend : freinage fort.
local function solveOpen(P, idx, N, fix, weight, bend)
  local W = workspace(N)
  local nx, nz, rx, rz = P.nx, P.nz, P.rx, P.rz
  local sb, sh = P.scaleBend, P.scaleHug
  local d0, d1, d2, g = W.d0, W.d1, W.d2, W.g
  for u = 1, N - 2 do
    local a, b, c = idx[u - 1], idx[u], idx[u + 1]
    local cx0, cx1, cx2 = nx[a], -2 * nx[b], nx[c]
    local cz0, cz1, cz2 = nz[a], -2 * nz[b], nz[c]
    local qx, qz = rx[a] - 2 * rx[b] + rx[c], rz[a] - 2 * rz[b] + rz[c]
    -- 1.0.3 : sur une ligne droite le poids porte sur la flexion par rapport à la route (dérivée seconde du décalage).
    local ws = math.max(0, (weight and weight[b] or 1) - 1) * sb
    local wb = (bend and bend[b] or 1) * sb
    g[u - 1] = g[u - 1] + wb * (cx0 * qx + cz0 * qz)
    g[u] = g[u] + wb * (cx1 * qx + cz1 * qz)
    g[u + 1] = g[u + 1] + wb * (cx2 * qx + cz2 * qz)
    d0[u - 1] = d0[u - 1] + wb * (cx0 * cx0 + cz0 * cz0) + ws
    d0[u] = d0[u] + wb * (cx1 * cx1 + cz1 * cz1) + ws * 4
    d0[u + 1] = d0[u + 1] + wb * (cx2 * cx2 + cz2 * cz2) + ws
    d1[u - 1] = d1[u - 1] + wb * (cx0 * cx1 + cz0 * cz1) - ws * 2
    d1[u] = d1[u] + wb * (cx1 * cx2 + cz1 * cz2) - ws * 2
    d2[u - 1] = d2[u - 1] + wb * (cx0 * cx2 + cz0 * cz2) + ws
  end
  -- 1.0.7 : plus court chemin sur les lignes droites (la ligne garde le côté où elle sort et où elle entre).
  if weight then
    for u = 0, N - 2 do
      local a, b = idx[u], idx[u + 1]
      if weight[a] > 1.5 then
        local wd = M.HUG_WEIGHT * sh
        local qx, qz = rx[b] - rx[a], rz[b] - rz[a]
        g[u] = g[u] + wd * (-nx[a] * qx - nz[a] * qz)
        g[u + 1] = g[u + 1] + wd * (nx[b] * qx + nz[b] * qz)
        d0[u] = d0[u] + wd * (nx[a] * nx[a] + nz[a] * nz[a])
        d0[u + 1] = d0[u + 1] + wd * (nx[b] * nx[b] + nz[b] * nz[b])
        d1[u] = d1[u] - wd * (nx[a] * nx[b] + nz[a] * nz[b])
      end
    end
  end
  for u = 0, N - 1 do
    d0[u] = d0[u] + M.REGUL
    local i = idx[u]
    if fix and fix[u] then
      W.L[u], W.U[u] = fix[u], fix[u]
    else
      W.L[u], W.U[u] = P.L[i], P.U[i]
    end
  end
  platform.yield()
  return solveBox(W, N)
end

-- Courbure minimale sur toute la ligne. Boucle : coupée sur sa partie la plus droite et résolue ouverte avec
-- OVERLAP_M de recouvrement de chaque côté, puis la jointure résolue de nouveau, bouts tenus. Ligne ouverte :
-- résolue d'un bout à l'autre (ses deux premiers et deux derniers points sont tenus par leurs bornes).
local function minCurvature(P, weight, bend)
  local n, h = P.n, P.h
  local res = buf(n)
  if not P.closed then
    local idx = {}
    for u = 0, n - 1 do idx[u] = u end
    local x = solveOpen(P, idx, n, nil, weight, bend)
    for u = 0, n - 1 do res[u] = x[u] end
    return res
  end
  local kc, half = math.max(1, round(M.CUT_CURV_M / h)), math.max(1, round(M.CUT_HALF_M / h))
  local kap = buf(n)
  for i = 0, n - 1 do kap[i] = curvAt(P.rx, P.rz, n, true, i, kc) end
  local cut, best = 0, math.huge
  local sum = 0
  for t = -half, half do sum = sum + kap[t % n] end
  for i = 0, n - 1 do
    if sum < best then best, cut = sum, i end
    sum = sum - kap[(i - half) % n] + kap[(i + half + 1) % n]
  end
  local over = math.min(round(M.OVERLAP_M / h), math.floor(n / 2))
  local N = n + 2 * over
  local idx = {}
  for u = 0, N - 1 do idx[u] = (cut - over + u) % n end
  local x = solveOpen(P, idx, N, nil, weight, bend)
  for u = over, over + n - 1 do res[idx[u]] = x[u] end
  -- La jointure : sur une longue ligne droite les bouts libres l'atteignent encore (toute droite en vaut une autre).
  local wSeam = math.min(math.max(round(M.SEAM_MIN_M / h), math.floor(n * M.SEAM_SHARE)), math.floor(n / 2) - 2)
  if wSeam >= 3 then
    local N2 = 2 * wSeam + 1
    local idx2, fix = {}, {}
    for t = 0, N2 - 1 do idx2[t] = (cut - wSeam + t) % n end
    for _, t in ipairs({ 0, 1, N2 - 2, N2 - 1 }) do fix[t] = res[idx2[t]] end
    local x2 = solveOpen(P, idx2, N2, fix, weight, bend)
    for t = 2, N2 - 3 do res[idx2[t]] = x2[t] end
  end
  return res
end

-- Interpolation Catmull-Rom des valeurs de contrôle ctrl[0..nc-1] (boucle) ou ctrl[0..nc] (ouverte) au point i.
local function controlValue(P, R, ctrl, i)
  local nc = R.nc
  local u = P.s[i] / P.total * nc
  local i1 = math.floor(u)
  local t = u - i1
  local p0, p1, p2, p3
  if P.closed then
    p0, p1, p2, p3 = ctrl[(i1 - 1) % nc], ctrl[i1 % nc], ctrl[(i1 + 1) % nc], ctrl[(i1 + 2) % nc]
  else
    p0, p1 = ctrl[clamp(i1 - 1, 0, nc)], ctrl[clamp(i1, 0, nc)]
    p2, p3 = ctrl[clamp(i1 + 1, 0, nc)], ctrl[clamp(i1 + 2, 0, nc)]
  end
  return 0.5 * (2 * p1 + (-p0 + p2) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t * t
    + (-p0 + 3 * p1 - 3 * p2 + p3) * t * t * t)
end

-- Réglage fin (1.0.3) : les décalages des points de contrôle sont poussés un par un ; un essai est gardé quand
-- le tour devient plus rapide dans notre modèle. Écarts de 64, 32, 16 puis 8 m.
-- Le profil de vitesse est mis à jour de façon incrémentale et exacte : seuls les points dont la courbure change
-- sont recalculés, puis la passe avant (accélération) et la passe arrière (freinage) avancent jusqu'à retrouver
-- leurs anciennes valeurs ; le reste du tour ne peut pas changer.
local function refine(P, a, report)
  local n, closed = P.n, P.closed
  local cur = buf(n)
  for i = 0, n - 1 do cur[i] = a[i] end
  local q = math.max(1, round(M.REF_SPACING_M / P.h))
  local m = closed and math.floor(n / q) or math.floor((n - 1) / q) + 1
  if m < 16 then return cur, 0 end
  -- Points évalués : un point du fichier sur q (pas proche de REF_SPACING_M), plus le dernier d'une ligne ouverte.
  local sta, evalOf = {}, {}
  for j = 0, m - 1 do sta[j] = j * q end
  if not closed then sta[m - 1] = n - 1 end
  for j = 0, m - 1 do evalOf[sta[j]] = j end
  local x, z = buf(m), buf(m)
  for j = 0, m - 1 do
    local i = sta[j]
    x[j], z[j] = P.rx[i] + P.nx[i] * cur[i], P.rz[i] + P.nz[i] * cur[i]
  end
  local p = P.params
  local K = math.max(1, round(speed.CURV_SMOOTH_M / (P.h * q)))
  local cap2 = speed.V_CAP_MS * speed.V_CAP_MS
  local ds, kr, ks, vl2, f2, b2, v = buf(m), buf(m), buf(m), buf(m), buf(m), buf(m), buf(m)
  local function w(j) if closed then return j % m end return j end
  local function valid(j) return closed or (j >= 0 and j < m) end
  local function segLen(j)
    if not closed and j >= m - 1 then return 0 end
    local i, k = w(j), w(j + 1)
    local dx, dz = x[k] - x[i], z[k] - z[i]
    return math.sqrt(dx * dx + dz * dz)
  end
  local function rawK(j)
    if not closed and (j <= 0 or j >= m - 1) then return 0 end
    return curv3(x, z, w(j - 1), w(j), w(j + 1))
  end
  local function smoothK(j)
    local sum, len = 0, 0
    for t = -K, K do
      if valid(j + t) then
        local jj = w(j + t)
        local wt = ds[jj] > 0 and ds[jj] or 1e-3
        sum, len = sum + kr[jj] * wt, len + wt
      end
    end
    return len > 0 and sum / len or 0
  end
  local function lat2(k)
    local r = k > 1e-9 and math.max(speed.MIN_RADIUS_M, 1 / k) or math.huge
    return math.min(cap2, p.aLat * r)
  end
  local function fwdAt(j)
    if not closed and j == 0 then return vl2[0] end
    local i = w(j - 1)
    return math.min(vl2[w(j)], f2[i] + 2 * p.aLong * ds[i])
  end
  local function bwdAt(j)
    if not closed and j == m - 1 then return vl2[m - 1] end
    local i = w(j)
    return math.min(vl2[i], b2[w(j + 1)] + 2 * p.dMax * ds[i])
  end
  local function segT(j, dsj)
    if not closed and (j < 0 or j >= m - 1) then return 0 end
    local vm = (v[w(j)] + v[w(j + 1)]) * 0.5
    return vm > 0.1 and dsj / vm or 0
  end
  -- Profil complet (deux tours de passes sur une boucle, comme speed_model.envelope).
  for j = 0, m - 1 do ds[j] = segLen(j) end
  for j = 0, m - 1 do kr[j] = rawK(j) end
  for j = 0, m - 1 do ks[j] = smoothK(j); vl2[j] = lat2(ks[j]); f2[j], b2[j] = vl2[j], vl2[j] end
  local laps = closed and 2 or 1
  for _ = 1, laps do for j = closed and 0 or 1, m - 1 do f2[j] = fwdAt(j) end end
  for _ = 1, laps do for j = closed and m - 1 or m - 2, 0, -1 do b2[j] = bwdAt(j) end end
  for j = 0, m - 1 do v[j] = math.sqrt(math.min(f2[j], b2[j])) end
  platform.yield()

  local cand = buf(n)
  local evals = 0
  -- Premier point du fichier d'abscisse ≥ s (s ramené dans le tour sur une boucle).
  local function firstAt(s)
    if closed then s = s % P.total end
    if s > P.s[n - 1] then return closed and 0 or n - 1 end
    local lo, hi = 0, n - 1
    while lo < hi do
      local mid = math.floor((lo + hi) / 2)
      if P.s[mid] < s then lo = mid + 1 else hi = mid end
    end
    return lo
  end
  -- Valeurs d'avant l'essai (tableau, indice, valeur), pour le défaire.
  local savedArr, savedIdx, savedVal, nSaved = {}, {}, {}, 0
  local function set(arr, j, val)
    nSaved = nSaved + 1
    savedArr[nSaved], savedIdx[nSaved], savedVal[nSaved] = arr, j, arr[j]
    arr[j] = val
  end
  local function rollback()
    for k = nSaved, 1, -1 do
      local arr = savedArr[k]
      arr[savedIdx[k]] = savedVal[k]
    end
    nSaved = 0
  end
  -- Gain de temps (s, négatif = plus rapide) si les points évalués ja..jb (indices déroulés) prennent les positions
  -- (nx, nz) ; l'état reste modifié, rollback() le rétablit.
  local oldDs = {}
  local function evaluate(ja, jb, nxs, nzs)
    nSaved = 0
    for t = 0, jb - ja do
      local j = w(ja + t)
      set(x, j, nxs[t]); set(z, j, nzs[t])
    end
    local r0, r1 = ja - 1, jb
    if not closed then r0, r1 = math.max(0, r0), math.min(m - 2, r1) end
    for j = r0, r1 do
      local jj = w(j)
      oldDs[jj] = ds[jj]
      set(ds, jj, segLen(j))
    end
    local k0, k1 = ja - 1, jb + 1
    if not closed then k0, k1 = math.max(0, k0), math.min(m - 1, k1) end
    for j = k0, k1 do set(kr, w(j), rawK(j)) end
    local ca, cb = ja - 1 - K, jb + 1 + K
    if not closed then ca, cb = math.max(0, ca), math.min(m - 1, cb) end
    if closed and cb - ca + 1 > m then ca, cb = 0, m - 1 end
    for j = ca, cb do
      local jj = w(j)
      set(ks, jj, smoothK(j))
      set(vl2, jj, lat2(ks[jj]))
    end
    -- Passe avant depuis ca, jusqu'à retrouver l'ancienne valeur après cb.
    local fEnd
    do
      local j = ca
      while true do
        if not closed and j > m - 1 then fEnd = m - 1; break end
        if closed and j - ca >= 2 * m then fEnd = j - 1; break end
        local nv = fwdAt(j)
        local jj = w(j)
        if j > cb and nv == f2[jj] then fEnd = j - 1; break end
        set(f2, jj, nv)
        j = j + 1
      end
    end
    local bStart
    do
      local j = cb
      while true do
        if not closed and j < 0 then bStart = 0; break end
        if closed and cb - j >= 2 * m then bStart = j + 1; break end
        local nv = bwdAt(j)
        local jj = w(j)
        if j < ca and nv == b2[jj] then bStart = j + 1; break end
        set(b2, jj, nv)
        j = j - 1
      end
    end
    local lo, hi = math.min(ca, bStart), math.max(fEnd, cb)
    local s0, s1 = lo - 1, hi
    if closed and s1 - s0 + 1 > m then s0, s1 = 0, m - 1 end
    if not closed then s0, s1 = math.max(0, s0), math.min(m - 2, s1) end
    local old = 0
    for j = s0, s1 do
      local jj = w(j)
      old = old + segT(j, oldDs[jj] or ds[jj])
      oldDs[jj] = nil
    end
    local v0, v1 = lo, hi
    if closed and v1 - v0 + 1 > m then v0, v1 = 0, m - 1 end
    if not closed then v0, v1 = math.max(0, v0), math.min(m - 1, v1) end
    for j = v0, v1 do
      local jj = w(j)
      set(v, jj, math.sqrt(math.min(f2[jj], b2[jj])))
    end
    local new = 0
    for j = s0, s1 do new = new + segT(j, ds[w(j)]) end
    return new - old
  end
  local nxs, nzs, list = {}, {}, {}
  for _, span in ipairs(M.REFINE_SPANS_M) do
    -- Un saut de plusieurs kilomètres entre deux points ne crée aucune
    -- information nouvelle. Éviter les contrôles sans échantillon à régler.
    local nc = math.min(closed and m or m - 1, math.max(M.REFINE_MIN_CONTROLS, round(P.total / span)))
    local R = { nc = nc }
    local ctrl = {}
    for k = 0, nc do ctrl[k] = 0 end
    local base = buf(n)
    for i = 0, n - 1 do base[i] = cur[i] end
    local steps = span >= M.REFINE_LONG_SPAN_M and M.REFINE_STEPS_LONG_M or M.REFINE_STEPS_SHORT_M
    local first, last = closed and 0 or 1, nc - 1
    local function try(k, value)
      local keep = ctrl[k]
      ctrl[k] = value
      -- Le point de contrôle k agit sur les abscisses entre k - 2 et k + 2 écarts.
      local s0, s1 = (k - 2) * P.total / nc, (k + 2) * P.total / nc
      if not closed then s0, s1 = math.max(0, s0), math.min(P.total, s1) end
      local nList = 0
      local i = firstAt(s0)
      local width = s1 - s0
      local ja, cnt = nil, 0
      while nList < n do
        local covered = closed and (P.s[i] - s0) % P.total or P.s[i] - s0
        if covered > width then break end
        local val = base[i] + controlValue(P, R, ctrl, i)
        if val < P.L[i] - 1e-6 or val > P.U[i] + 1e-6 then ctrl[k] = keep; return false end
        cand[i] = val
        nList = nList + 1
        list[nList] = i
        local j = evalOf[i]
        if j then
          if not ja then ja = j end
          nxs[cnt], nzs[cnt] = P.rx[i] + P.nx[i] * val, P.rz[i] + P.nz[i] * val
          cnt = cnt + 1
        end
        i = i + 1
        if i >= n then
          if not closed then break end
          i = 0
        end
      end
      if not ja then ctrl[k] = keep; return false end
      local gain = evaluate(ja, ja + cnt - 1, nxs, nzs)
      evals = evals + 1
      if evals % 32 == 0 then platform.yield() end
      if gain < -M.REFINE_GAIN_S then
        for t = 1, nList do cur[list[t]] = cand[list[t]] end
        return true
      end
      rollback()
      ctrl[k] = keep
      return false
    end
    for _, step in ipairs(steps) do
      for _ = 1, M.REFINE_SWEEPS do
        local any = false
        for k = first, last do
          if k % 128 == 127 then platform.yield() end
          if try(k, ctrl[k] + step) or try(k, ctrl[k] - step) then any = true end
        end
        if report then report(span, step) end
        if not any then break end
      end
    end
  end
  return cur, evals
end

---Décalages latéraux de la trajectoire idéale, point par point, le long de la normale gauche de chaque point.
---@param o table  -- n, closed, x, z, nx, nz, s, total (abscisses du fichier), lo, hi (bornes des décalages, m),
---                -- params (speed_model.params), refine (bool, défaut vrai), report (fun(span, step)?)
---@return ffi.cdata* off, table info
function M.solve(o)
  local n = o.n
  local P = { n = n, closed = o.closed, x = o.x, z = o.z, nx = o.nx, nz = o.nz, s = o.s, total = o.total,
    lo = o.lo, hi = o.hi }
  local steps = {}
  for i = 0, n - (o.closed and 1 or 2) do
    local j = (i + 1) % n
    steps[#steps + 1] = math.sqrt((o.x[j] - o.x[i]) ^ 2 + (o.z[j] - o.z[i]) ^ 2)
  end
  table.sort(steps)
  P.h = math.max(0.05, steps[math.max(1, math.floor(#steps / 2))] or 1)
  P.scaleBend = (M.REF_SPACING_M / P.h) ^ 3
  P.scaleHug = M.REF_SPACING_M / P.h
  local p = o.params
  P.params = { aLat = p.aLatG * speed.G, aLong = p.aLong, dMax = p.dMax }
  -- Référence : milieu de piste lissé ; inconnue a = décalage par rapport à elle.
  P.c = reference(P)
  P.rx, P.rz, P.L, P.U = buf(n), buf(n), buf(n), buf(n)
  for i = 0, n - 1 do
    P.rx[i], P.rz[i] = o.x[i] + o.nx[i] * P.c[i], o.z[i] + o.nz[i] * P.c[i]
    P.L[i], P.U[i] = o.lo[i] - P.c[i], o.hi[i] - P.c[i]
  end
  -- Ligne ouverte : ses deux premiers et deux derniers points restent sur la ligne actuelle (départ et arrivée),
  -- pour la courbure minimale comme pour le réglage fin.
  if not o.closed then
    for _, i in ipairs({ 0, 1, n - 2, n - 1 }) do
      local held = clamp(-P.c[i], P.L[i], P.U[i])
      P.L[i], P.U[i] = held, held
    end
  end
  local weight = straightWeights(P)
  local a = minCurvature(P, weight, nil)
  local bend = brakeWeights(P, a)
  if bend then a = minCurvature(P, weight, bend) end
  local evals = 0
  if o.refine ~= false then a, evals = refine(P, a, o.report) end
  local off = buf(n)
  for i = 0, n - 1 do off[i] = clamp(P.c[i] + a[i], o.lo[i], o.hi[i]) end
  return off, { spacing = P.h, braking = bend ~= nil, evals = evals }
end

M._internal = { profileSeq = profileSeq, scratch = scratch, solvePenta = solvePenta }

return M
