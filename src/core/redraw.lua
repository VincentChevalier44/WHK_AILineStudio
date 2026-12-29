-- Outils de l'éditeur qui déplacent des points (PDR §10.1) : Sélectionner (déplacement avec atténuation),
-- Redessiner (tracé libre entre deux points ancrés), Marges de piste. Pur : chaque fonction rend un nouveau
-- document ou modifie une copie fournie par l'appelant ; jamais le document courant.
local edit = require('src/core/edit')
local ffi = require('ffi')
local platform = require('src/core/platform')
local spline = require('src/core/spline_io')

local M = {}
local F = spline.F

M.MAX_POINTS = spline.MAX_POINTS
M.MIN_PATH_POINTS = 2
M.PATH_SMOOTH_ITERS = 4 -- itérations du lissage du tracé libre
M.MAX_MARGIN_M = 15 -- m : marge latérale maximale écrite

-- Champs interpolés entre deux points d'origine (rôle confirmé, V-03) ; les autres sont copiés du plus proche.
local INTERP = { F.speed, F.gas, F.brake, F.sideLeft, F.sideRight }

---Poids de l'atténuation d'un déplacement à distance d (le long de la ligne) pour un rayon r.
---@param d number
---@param r number
---@param mode string   -- 'soft' (cosinus) | 'linear'
---@return number
function M.weight(d, r, mode)
  if r <= 0 then
    return d <= 0 and 1 or 0
  end
  if d >= r then
    return 0
  end
  if mode == 'linear' then
    return 1 - d / r
  end
  return edit.falloff(d, r)
end

---Déplace des points ancrés : chaque ancre i reçoit (dx, dz), les points voisins une part atténuée selon leur
---distance le long de la ligne (rayon r). Modifie doc (copie) ; renvoie la plage touchée.
---@param doc table          -- copie à modifier (positions de départ = celles de line)
---@param line geometry.Line -- vue AVANT déplacement
---@param anchors integer[]
---@param dx number
---@param dz number
---@param r number           -- m
---@param mode string
---@param edges table?
---@return integer? i0, integer? i1
function M.move(doc, line, anchors, dx, dz, r, mode, edges)
  if #anchors == 0 then
    return nil
  end
  local w = {}
  for _, a in ipairs(anchors) do
    local sa = line.s[a]
    for _, i in ipairs(edit.window(line, sa, sa, r)) do
      local d = line:separation(sa, line.s[i])
      local k = M.weight(d, r, mode)
      if k > (w[i] or 0) then
        w[i] = k
      end
    end
  end
  local p = line.doc.points
  local lo, hi
  for i, k in pairs(w) do
    if k > 0 then
      doc.points[i].x = p[i].x + dx * k
      doc.points[i].z = p[i].z + dz * k
      lo = lo and math.min(lo, i) or i
      hi = hi and math.max(hi, i) or i
    end
  end
  if not lo then
    return nil
  end
  -- Sur une boucle, une plage qui touche les deux bouts est recalculée en entier.
  if line.closed and lo == 0 and hi == line.n - 1 then
    edit.refresh(doc, true, 0, line.n - 1, edges)
  else
    edit.refresh(doc, line.closed, lo, hi, edges)
  end
  return lo, hi
end

-- Lissage laplacien d'une polyligne (extrémités fixes).
local function smoothPath(pts, k, iters)
  for _ = 1, iters do
    local nx, nz = {}, {}
    for j = 2, #pts - 1 do
      nx[j] = pts[j].x + k * ((pts[j - 1].x + pts[j + 1].x) / 2 - pts[j].x)
      nz[j] = pts[j].z + k * ((pts[j - 1].z + pts[j + 1].z) / 2 - pts[j].z)
    end
    for j = 2, #pts - 1 do
      pts[j].x, pts[j].z = nx[j], nz[j]
    end
  end
end

-- Rééchantillonne une polyligne à pas constant (au moins un point intérieur si elle est plus longue qu'un pas).
local function resample(pts, step, capacity)
  local total = 0
  local cum = { 0 }
  for j = 2, #pts do
    total = total + math.sqrt((pts[j].x - pts[j - 1].x) ^ 2 + (pts[j].z - pts[j - 1].z) ^ 2)
    cum[j] = total
  end
  if total <= 0 or total ~= total then return nil, 'editor.draw.short' end
  local m = math.max(1, math.floor(total / step + 0.5))
  if m - 1 > capacity then return nil, 'editor.draw.tooMany' end
  local out = {}
  local j = 2
  for k = 1, m - 1 do
    if k % 512 == 0 then platform.yield() end
    local target = total * k / m
    while j < #pts and cum[j] < target do
      j = j + 1
    end
    local seg = cum[j] - cum[j - 1]
    local u = seg > 0 and (target - cum[j - 1]) / seg or 0
    out[#out + 1] = {
      x = pts[j - 1].x + (pts[j].x - pts[j - 1].x) * u,
      z = pts[j - 1].z + (pts[j].z - pts[j - 1].z) * u,
    }
  end
  return out
end

-- Pas médian de la ligne (m).
local function medianStep(line)
  local list = {}
  local stride = math.max(1, math.floor(line.n / 512))
  for i = 0, line.n - 2, stride do
    list[#list + 1] = line:segLen(i)
  end
  table.sort(list)
  return math.max(0.5, list[math.floor(#list / 2) + 1] or 2.5)
end
M.medianStep = medianStep

---Remplace les points entre deux ancres A et B (exclues) par un tracé libre, rééchantillonné au pas de la ligne.
---Les champs confirmés sont interpolés à la même fraction du passage remplacé ; les autres sont copiés du point
---d'origine le plus proche (jamais inventés). Les ancres et le reste du tour ne bougent pas.
---@param line geometry.Line      -- vue du document courant
---@param iA integer
---@param iB integer              -- iA < iB (un passage qui franchit le point 0 est refusé)
---@param path {x:number, z:number}[]  -- tracé à la souris, monde (m)
---@param opts {smooth:number?, join:number?, edges:table?, guard:number?}?
---@return table? doc, string? reasonKey
function M.replaceSpan(line, iA, iB, path, opts)
  opts = opts or {}
  if iA < 0 or iB >= line.n or iA % 1 ~= 0 or iB % 1 ~= 0 or iA >= iB then
    return nil, 'editor.draw.order'
  end
  if #path < M.MIN_PATH_POINTS then
    return nil, 'editor.draw.short'
  end
  local src = line.doc
  local pA, pB = src.points[iA], src.points[iB]
  local pts = { { x = pA.x, z = pA.z } }
  for _, q in ipairs(path) do
    pts[#pts + 1] = { x = q.x, z = q.z }
  end
  pts[#pts + 1] = { x = pB.x, z = pB.z }
  if (opts.smooth or 0) > 0 then
    smoothPath(pts, math.min(0.9, opts.smooth), M.PATH_SMOOTH_ITERS)
  end
  local keep = src.n - (iB - iA - 1)
  local mid, reason = resample(pts, medianStep(line), M.MAX_POINTS - keep)
  if not mid then return nil, reason end
  local m, n = #mid, keep + #mid
  if n < spline.MIN_POINTS then return nil, 'editor.draw.short' end
  local doc = {}
  for k, v in pairs(src) do
    doc[k] = v
  end
  doc.n = n
  doc.points = ffi.new('whk_ai_point[?]', n)
  doc.extra = ffi.new('whk_ai_extra[?]', n)
  ffi.copy(doc.points, src.points, (iA + 1) * spline.POINT_SIZE)
  ffi.copy(doc.extra, src.extra, (iA + 1) * spline.EXTRA_SIZE)
  local tail = src.n - iB
  ffi.copy(doc.points + iA + 1 + m, src.points + iB, tail * spline.POINT_SIZE)
  ffi.copy(doc.extra + iA + 1 + m, src.extra + iB, tail * spline.EXTRA_SIZE)
  local sA, sB = line.s[iA], line.s[iB]
  for k, q in ipairs(mid) do
    if k % 256 == 0 then platform.yield() end
    local f = k / (m + 1)
    local s = sA + (sB - sA) * f
    local i, u = line:locate(s)
    local near = u < 0.5 and i or line:wrap(i + 1)
    local dst = iA + k
    ffi.copy(doc.extra + dst, src.extra + near, spline.EXTRA_SIZE)
    for _, fld in ipairs(INTERP) do
      doc.extra[dst].v[fld] = line:extraAt(s, fld)
    end
    local _, y = line:pointAt(s)
    doc.points[dst].x, doc.points[dst].y, doc.points[dst].z = q.x, y, q.z
  end
  local iEnd = iA + m + 1
  edit.refresh(doc, line.closed, iA, iEnd, opts.edges)
  -- Raccords : lissage sur la longueur demandée autour des deux ancres.
  if (opts.join or 0) > 0 then
    local geometry = require('src/core/geometry')
    local nl = geometry.line(doc, line.closed)
    for _, a in ipairs({ iA, iEnd }) do
      local idx = edit.window(nl, nl.s[a], nl.s[a], opts.join)
      edit.smooth(doc, line.closed, idx, 1, nil, nil, opts.edges)
    end
  end
  -- Rester sur la piste : un point au-delà de la garde est ramené vers l'intérieur.
  if opts.edges and opts.edges.ref and opts.guard then
    M.keepInside(doc, line.closed, iA, iEnd, opts.edges, opts.guard)
  end
  return doc
end

---Ramène vers l'intérieur les points [i0, i1] à moins de guard (m) d'un bord, perpendiculairement à la ligne de
---référence des bords.
---@param doc table
---@param closed boolean
---@param i0 integer
---@param i1 integer
---@param edges table   -- avec edges.ref (ligne de référence)
---@param guard number
function M.keepInside(doc, closed, i0, i1, edges, guard)
  local moved = false
  for i = i0, i1 do
    local pt = doc.points[i]
    local s, mL, mR = edges.margin(pt.x, pt.z, pt.y)
    if s then
      local shift = 0
      if mL < guard then
        shift = -(guard - mL)
      elseif mR < guard then
        shift = guard - mR
      end
      if shift ~= 0 then
        local pr = edges.ref:project(pt.x, pt.z)
        local nx, nz = edges.ref:leftNormal(pr.i)
        pt.x, pt.z = pt.x + nx * shift, pt.z + nz * shift
        moved = true
      end
    end
  end
  if moved then
    edit.refresh(doc, closed, i0, i1, edges)
  end
end

---Règle les marges (sideLeft / sideRight) d'une plage de points. Avec des bords connus, la marge est bornée à
---la distance au bord moins la garde ; avec des bords tirés des champs eux-mêmes (hors jeu), elle ne dépasse
---jamais la valeur d'origine (on ne peut pas savoir s'il y a plus de place).
---@param doc table       -- copie à modifier
---@param line geometry.Line
---@param idx integer[]
---@param a number        -- m, côté sideLeft
---@param b number        -- m, côté sideRight
---@param edges table?
---@param guard number
---@param origin table?   -- document d'origine (borne hors jeu)
function M.setMargins(doc, line, idx, a, b, edges, guard, origin)
  a = math.max(0, math.min(M.MAX_MARGIN_M, a))
  b = math.max(0, math.min(M.MAX_MARGIN_M, b))
  for _, i in ipairs(idx) do
    local ev = doc.extra[i].v
    local la, lb = a, b
    if edges and edges.source ~= 'sides' then
      local s, mL, mR = edges.margin(line.doc.points[i].x, line.doc.points[i].z, line.doc.points[i].y)
      if s then
        la, lb = math.min(la, math.max(0, mL - guard)), math.min(lb, math.max(0, mR - guard))
      end
    elseif origin and origin.n == doc.n then
      local ov = origin.extra[i].v
      la, lb = math.min(la, ov[F.sideLeft]), math.min(lb, ov[F.sideRight])
    end
    ev[F.sideLeft], ev[F.sideRight] = la, lb
  end
end

return M
