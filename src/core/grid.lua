-- Grille spatiale de fin des splines IA, variante imbriquée (V-02) : reconstruction exacte, octet pour octet.
--
-- Règle établie par rétro-ingénierie sur les fixtures et sur le corpus installé (aucune approximation) :
--   1. Bornes (float32) : maxX = max(0, max des x) + 350 ; maxZ = max(0, max des z) + 350 (le maximum part de 0) ;
--      minX = min des x − 350 ; minZ = min des z − 350 (le minimum ne part pas de 0). Y vaut +0,0 dans les deux.
--      Les x et z sont ceux des points du fichier ; y n'intervient nulle part.
--   2. En-tête : maxX, 0, maxZ, minX, 0, minZ (float32) ; k = 10 (int32) ; pas = 10,0 (float32) ;
--      nx = (int)((maxX − minX) / pas), nz = (int)((maxZ − minZ) / pas), calculs en float32 puis troncature.
--   3. Cellules : x externe, z interne. Centre de la cellule (i, j) : (minX + 10·i + 5, minZ + 10·j + 5) en float32.
--      Chaque cellule contient exactement k = 10 index : les 10 points les plus proches du centre, en distance 2D
--      float32 d = sqrtf(dx·dx + dz·dz), avec dx = x − cx et dz = z − cz arrondis en float32 à chaque opération.
--   4. Égalités de distance (fréquentes en float32 loin du tracé) : l'ordre est celui que produit std::sort de la
--      STL de Microsoft (introsort : partition « grasse », médiane de neuf au-delà de 40 éléments, tri par insertion
--      à 32 éléments ou moins, tri par tas si la profondeur dépasse 1,5·log2 N) appliqué au tableau 0..N−1 entier,
--      comparateur d[a] < d[b]. Un tri stable, partial_sort, une file de priorité ou un tri par insertion ne
--      reproduisent pas ces cellules ; cet introsort les reproduit toutes.
-- Preuves (17/12/2026) :
--   - fixtures : 16/16 grilles imbriquées reproduites octet pour octet (tests/test_grid.lua) ;
--   - corpus installé (586 fichiers .ai, lecture seule) : 365/393 grilles imbriquées reproduites octet pour octet.
--     Les 28 autres sont compatibles avec une grille construite sur d'autres points que ceux du fichier
--     (prouvé pour 1) : 23 ont des bornes d'en-tête incompatibles avec les points (sx_lemans ×18, la_canyons ×4
--     dont 2 aux dimensions différentes, fn_redbullring/layout_national) ; 5 ont l'en-tête attendu mais gardent
--     des points plus loin de 0,7 à 3,9 m que le 10e voisin réel, pris principalement dans des segments contigus
--     de la ligne. Preuve pour l'un d'eux : sx_lemans/chicane « fast_lane__from Kavoriken doesnt cut last red
--     kurb.ai » a exactement la grille que build produit avec les points du fichier voisin « …cuts last red kurb.ai ».
--   - ambiguïtés sans effet observable : les variantes de calcul du centre ((min + 10i) + 5, min + (10i + 5),
--     min + (i + 0,5)·10) donnent les mêmes float32 sur les 224 424 centres du corpus ; nx et nz calculés en
--     float32 ou en double sont égaux sur les 393 grilles. La forme retenue est celle du float32 pas à pas.
--
-- Mise en œuvre : kd-tree pour les 11 plus proches de chaque centre (11 pour voir une égalité au 10e rang).
-- Si les 11 distances sont toutes distinctes, les 10 premières sont l'unique résultat possible de tout tri.
-- Sinon seulement, l'introsort est rejoué sur les N points, élagué aux sous-intervalles qui touchent [0, 10) :
-- partition, insertion et tas n'agissent qu'à l'intérieur de leur intervalle, l'élagage est donc exact.
-- Coût : O(N log N + cellules · log N + cellules à égalité · N). Les cellules à égalité (2,5 % à Nordschleife,
-- 7,6 % à Isle of Man, plus loin du tracé = float32 plus grossier) imposent un passage sur les N points chacune :
-- c'est le prix de l'exactitude (l'ordre des égalités dépend du tableau entier). Mesures hors jeu (LuaJIT 2.1) :
-- temps mural (os.clock sous Windows), machine partagée : Nordschleife (13 323 points, 375 231 cellules) ≈ 3 à
-- 4,5 s ; Isle of Man (38 449 points, 3,35 M cellules) 190 à 250 s, jusqu'à 20 min sous forte charge.
-- Mémoire : tampon de la grille + la chaîne renvoyée (2 × 147 Mo pour Isle of Man) + O(N) de travail.
local ffi = require('ffi')
local platform = require('src/core/platform')

local M = {}

M.K = 10 -- index par cellule, et champ k de l'en-tête (10 dans 393/393 grilles imbriquées)
M.STEP = 10.0 -- m, côté d'une cellule (10,0 dans 393/393)
M.MARGIN = 350.0 -- m, marge ajoutée autour des points
M.MAX_BYTES = 512 * 1024 * 1024 -- octets : garde-fou mémoire (la plus grosse grille connue fait ≈ 147 Mo)
M.YIELD_EVERY = 2000 -- unités de travail (cellules, points relus) entre deux platform.yield()

local LEAF = 8 -- points par feuille du kd-tree
local ISORT_MAX = 32 -- std::sort MSVC : tri par insertion à partir de cette taille
local MEDIAN9_MIN = 40 -- std::sort MSVC : médiane de neuf au-delà de cette taille
local PRUNE_SLACK = 1e-6 -- relatif : la distance float32 s'écarte de la vraie de moins de 3e-7 en relatif

local floor, sqrt, huge = math.floor, math.sqrt, math.huge

-- Arrondi float32 : une seule opération faite en double puis arrondie donne le résultat float32 exact.
local f32b = ffi.new('float[1]')
local function f32(v)
  f32b[0] = v
  return f32b[0]
end

---Distance 2D float32 entre un point et un centre de cellule (règle 3).
---@param px number
---@param pz number
---@param cx number
---@param cz number
---@return number
local function dist(px, pz, cx, cz)
  local dx = f32(px - cx)
  local dz = f32(pz - cz)
  return f32(sqrt(f32(f32(dx * dx) + f32(dz * dz))))
end
M._dist = dist -- exposé pour les tests

---@class grid.Error
---@field code string  -- E_GRID_POINTS, E_NONFINITE, E_GRID_SIZE
---@field message string

local function err(code, message)
  return nil, { code = code, message = message }
end

---Bornes et dimensions de la grille d'un document (règles 1 et 2).
---@param doc spline.Doc
---@return {maxX:number, maxZ:number, minX:number, minZ:number, nx:integer, nz:integer, bytes:number}?, grid.Error?
function M.layout(doc)
  local n, pts = doc.n, doc.points
  if n < M.K then
    return err('E_GRID_POINTS', ('%d points : au moins %d requis'):format(n, M.K))
  end
  -- Le maximum part de 0 (constaté : marge > 350 m quand tous les x ou tous les z sont négatifs).
  local maxX, maxZ, minX, minZ = 0, 0, huge, huge
  for i = 0, n - 1 do
    local p = pts[i]
    local x, z = p.x, p.z
    if x ~= x or z ~= z or x == huge or x == -huge or z == huge or z == -huge then
      return err('E_NONFINITE', ('point %d : coordonnée non finie'):format(i))
    end
    if x > maxX then
      maxX = x
    end
    if z > maxZ then
      maxZ = z
    end
    if x < minX then
      minX = x
    end
    if z < minZ then
      minZ = z
    end
  end
  maxX, maxZ = f32(maxX + M.MARGIN), f32(maxZ + M.MARGIN)
  minX, minZ = f32(minX - M.MARGIN), f32(minZ - M.MARGIN)
  local nx = floor(f32(f32(maxX - minX) / M.STEP))
  local nz = floor(f32(f32(maxZ - minZ) / M.STEP))
  local bytes = 36 + 4 * nx + (4 + 4 * M.K) * nx * nz
  if bytes > M.MAX_BYTES then
    return err(
      'E_GRID_SIZE',
      ('grille de %d × %d cellules (%.0f Mo) : au-delà du garde-fou'):format(nx, nz, bytes / 2 ^ 20)
    )
  end
  return { maxX = maxX, maxZ = maxZ, minX = minX, minZ = minZ, nx = nx, nz = nz, bytes = bytes }
end

-- Contrôle rapide d'une grille source imbriquée à 10 voisins. Vérifier les bornes,
-- puis les cellules traversées par les points. Si la cellule exclut son propre point
-- au profit d'un voisin plus loin, elle ne correspond pas à cette trajectoire.
-- Aucun classement arbitraire des égalités, ni hypothèse sur les grilles plates.
local function probeGrid(doc, g)
  local bytes = #doc.gridSrc - doc.gridOffset
  if not g.nz or g.nx<1 or g.nz<1 or bytes~=36+g.nx*(4+44*g.nz) then return end
  local layout = M.layout(doc)
  if not layout then return end
  for _, key in ipairs({'nx','nz','minX','minZ','maxX','maxZ'}) do
    if g[key]~=layout[key] then return 'bounds' end
  end
  local raw = ffi.cast('const uint8_t*',doc.gridSrc) + doc.gridOffset
  local index = ffi.cast('const int32_t*',raw)
  local last = -1
  local far, cx, cz
  for i=0,doc.n-1 do
    if i%1024==1023 then platform.yield() end
    local p=doc.points[i]
    local x,z=floor((p.x-g.minX)/M.STEP),floor((p.z-g.minZ)/M.STEP)
    if x<0 or x>=g.nx or z<0 or z>=g.nz then return 'bounds' end
    local row=9+x*(1+11*g.nz)
    local cell=row+1+11*z
    if cell~=last then
      if index[row]~=g.nz or index[cell]~=M.K then return end
      last=cell
      cx,cz=f32(f32(g.minX+x*M.STEP)+M.STEP/2),f32(f32(g.minZ+z*M.STEP)+M.STEP/2)
      far=-1
      for j=1,M.K do
        local k=index[cell+j]
        if k<0 or k>=doc.n then return end
        local q=doc.points[k]
        local d=dist(q.x,q.z,cx,cz)
        if d<far then return 'order' end
        far=d
      end
    end
    if dist(p.x,p.z,cx,cz)<far then
      local found=false
      for j=1,M.K do
        if index[cell+j]==i then found=true; break end
      end
      if not found then return 'nearest' end
    end
  end
end

-- Le contenu d'origine est immuable. Une retouche géométrique force déjà
-- la reconstruction à l'enregistrement, sans autre action de l'utilisateur.
local checked=setmetatable({},{__mode='k'})
function M.issue(doc)
  local g=doc and doc.grid
  if not g or g.variant~='nested' or g.k~=M.K or g.step~=M.STEP or not doc.gridOffset
      or doc.gridOffset<0 or doc.gridOffset%4~=0 or type(doc.gridSrc)~='string' or doc.gridRaw or doc.hasGrid~=1
      or not require('src/core/spline_io').gridStillValid(doc) then return end
  if checked[doc]==nil then checked[doc]=probeGrid(doc,g) or false end
  return checked[doc] or nil
end

-- kd-tree implicite (tas : enfants 2i+1, 2i+2) sur les coordonnées x, z des points. Chaque nœud garde la boîte
-- serrée de ses points : la borne d'élagage ne dépend que de ces boîtes, pas de la qualité de la découpe.
local function buildTree(px, pz, n)
  local perm = ffi.new('int32_t[?]', n)
  for i = 0, n - 1 do
    perm[i] = i
  end
  local cap = 4 * floor(n / LEAF + 1) + 4
  local lo = ffi.new('int32_t[?]', cap)
  local hi = ffi.new('int32_t[?]', cap)
  local leaf = ffi.new('bool[?]', cap)
  local bx0 = ffi.new('double[?]', cap)
  local bx1 = ffi.new('double[?]', cap)
  local bz0 = ffi.new('double[?]', cap)
  local bz1 = ffi.new('double[?]', cap)

  -- Sélection rapide (Hoare) : place à `k` l'élément de rang k selon la coordonnée c (tableau px ou pz).
  local function select(c, a, b, k)
    while b - a > 1 do
      local pv = c[perm[floor((a + b) / 2)]]
      local i, j = a, b - 1
      while i <= j do
        while c[perm[i]] < pv do
          i = i + 1
        end
        while c[perm[j]] > pv do
          j = j - 1
        end
        if i <= j then
          perm[i], perm[j] = perm[j], perm[i]
          i, j = i + 1, j - 1
        end
      end
      if k <= j then
        b = j + 1
      elseif k >= i then
        a = i
      else
        return
      end
    end
  end

  local stack, sp = { 0 }, 1
  lo[0], hi[0] = 0, n
  while sp > 0 do
    local node = stack[sp]
    sp = sp - 1
    local a, b = lo[node], hi[node]
    local x0, x1, z0, z1 = huge, -huge, huge, -huge
    for i = a, b - 1 do
      local p = perm[i]
      local x, z = px[p], pz[p]
      if x < x0 then
        x0 = x
      end
      if x > x1 then
        x1 = x
      end
      if z < z0 then
        z0 = z
      end
      if z > z1 then
        z1 = z
      end
    end
    bx0[node], bx1[node], bz0[node], bz1[node] = x0, x1, z0, z1
    if b - a <= LEAF then
      leaf[node] = true
    else
      local mid = floor((a + b) / 2)
      select((x1 - x0 >= z1 - z0) and px or pz, a, b, mid)
      local l, r = 2 * node + 1, 2 * node + 2
      lo[l], hi[l], lo[r], hi[r] = a, mid, mid, b
      stack[sp + 1], stack[sp + 2] = l, r
      sp = sp + 2
    end
  end
  return { perm = perm, lo = lo, hi = hi, leaf = leaf, bx0 = bx0, bx1 = bx1, bz0 = bz0, bz1 = bz1 }
end

-- Introsort de la STL Microsoft (std::sort), sur le tableau d'index A comparé par les distances D.
-- Transcription fidèle : l'ordre des égalités en dépend (règle 4). Élagué aux intervalles qui touchent [0, KLIM).
local A, D, KLIM

local function lt(i, j)
  return D[A[i]] < D[A[j]]
end

local function swap(i, j)
  A[i], A[j] = A[j], A[i]
end

local function med3(f, m, l)
  if lt(m, f) then
    swap(m, f)
  end
  if lt(l, m) then
    swap(l, m)
    if lt(m, f) then
      swap(m, f)
    end
  end
end

local function median(f, m, l)
  if l - f > MEDIAN9_MIN then
    local s = floor((l - f + 1) / 8)
    med3(f, f + s, f + 2 * s)
    med3(m - s, m, m + s)
    med3(l - 2 * s, l - s, l)
    med3(f + s, m, l - s)
  else
    med3(f, m, l)
  end
end

-- Partition « grasse » : renvoie [pf, pl), le bloc des éléments égaux au pivot, déjà à sa place finale.
-- A[pf] reste toujours égal au pivot : sa distance pv est donc constante. Les distances sont finies ou +inf,
-- jamais NaN : « ni a < b ni b < a » équivaut à a == b.
local function partition(first, last)
  local mid = first + floor((last - first) / 2)
  median(first, mid, last - 1)
  local pv = D[A[mid]]
  local pf, pl = mid, mid + 1
  while first < pf and D[A[pf - 1]] == pv do
    pf = pf - 1
  end
  while pl < last and D[A[pl]] == pv do
    pl = pl + 1
  end
  local gf, gl = pl, pf
  while true do
    while gf < last do
      local dg = D[A[gf]]
      if pv < dg then -- luacheck: ignore 542
      elseif dg < pv then
        break
      else
        pl = pl + 1
        if pl - 1 ~= gf then
          swap(pl - 1, gf)
        end
      end
      gf = gf + 1
    end
    while first < gl do
      local dg = D[A[gl - 1]]
      if dg < pv then -- luacheck: ignore 542
      elseif pv < dg then
        break
      else
        pf = pf - 1
        if pf ~= gl - 1 then
          swap(pf, gl - 1)
        end
      end
      gl = gl - 1
    end
    if gl == first and gf == last then
      return pf, pl
    end
    if gl == first then
      if pl ~= gf then
        swap(pf, pl)
      end
      pl = pl + 1
      swap(pf, gf)
      pf, gf = pf + 1, gf + 1
    elseif gf == last then
      gl, pf = gl - 1, pf - 1
      if gl ~= pf then
        swap(gl, pf)
      end
      pl = pl - 1
      swap(pf, pl)
    else
      gl = gl - 1
      swap(gf, gl)
      gf = gf + 1
    end
  end
end

local function insertionSort(first, last)
  for nxt = first + 1, last - 1 do
    local val = A[nxt]
    local dv = D[val]
    if dv < D[A[first]] then
      for k = nxt, first + 1, -1 do
        A[k] = A[k - 1]
      end
      A[first] = val
    else
      local h = nxt
      while dv < D[A[h - 1]] do
        A[h] = A[h - 1]
        h = h - 1
      end
      A[h] = val
    end
  end
end

-- Tas (std::make_heap / std::sort_heap MSVC) sur [b, b + len) : _Push_heap_by_index, _Pop_heap_hole_by_index.
local function pushHeap(b, hole, top, val)
  local idx = floor((hole - 1) / 2)
  while top < hole and D[A[b + idx]] < D[val] do
    A[b + hole] = A[b + idx]
    hole = idx
    idx = floor((hole - 1) / 2)
  end
  A[b + hole] = val
end

local function popHoleByIndex(b, hole, bottom, val)
  local top, idx = hole, hole
  local maxNonLeaf = floor((bottom - 1) / 2)
  while idx < maxNonLeaf do
    idx = 2 * idx + 2
    if D[A[b + idx]] < D[A[b + idx - 1]] then
      idx = idx - 1
    end
    A[b + hole] = A[b + idx]
    hole = idx
  end
  if idx == maxNonLeaf and bottom % 2 == 0 then
    A[b + hole] = A[b + bottom - 1]
    hole = bottom - 1
  end
  pushHeap(b, hole, top, val)
end

local function heapSort(first, last)
  local len = last - first
  local hole = floor(len / 2)
  while hole > 0 do
    hole = hole - 1
    popHoleByIndex(first, hole, len, A[first + hole])
  end
  while len >= 2 do
    len = len - 1
    local val = A[first + len]
    A[first + len] = A[first]
    popHoleByIndex(first, 0, len, val)
  end
end

-- Boucle principale de std::sort (_Sort_unchecked), sans récursion : les deux sous-intervalles d'une partition
-- sont disjoints et chacun garde son propre compteur de profondeur (ideal), l'ordre de traitement est donc
-- indifférent. Seuls les intervalles qui commencent avant KLIM sont gardés : disjoints, ils sont au plus KLIM
-- à la fois sur la pile (KLIM = 10 dans build). Un tri complet (KLIM = n, tests seulement) pourrait dépasser
-- STACK : l'assert le signale alors au lieu d'écrire hors du tableau. Pile : triplets (first, last, ideal).
local STACK = 64
local stk = ffi.new('int32_t[?]', 3 * STACK)

local function introsort(n)
  local sp = 1
  stk[0], stk[1], stk[2] = 0, n, n
  while sp > 0 do
    sp = sp - 1
    local first, last, ideal = stk[3 * sp], stk[3 * sp + 1], stk[3 * sp + 2]
    while first < KLIM and last - first > ISORT_MAX and ideal > 0 do
      local m0, m1 = partition(first, last)
      ideal = floor(ideal / 2)
      ideal = ideal + floor(ideal / 2)
      -- MSVC trie d'abord la plus petite moitié puis boucle sur l'autre ; ici l'une est mise de côté.
      local f2, l2
      if m0 - first < last - m1 then
        f2, l2, first = first, m0, m1
      else
        f2, l2, last = m1, last, m0
      end
      if f2 < KLIM and l2 - f2 > 1 then
        assert(sp < STACK, 'grid : pile du tri saturée')
        stk[3 * sp], stk[3 * sp + 1], stk[3 * sp + 2] = f2, l2, ideal
        sp = sp + 1
      end
    end
    if first < KLIM then
      if last - first > ISORT_MAX then
        heapSort(first, last)
      elseif last - first > 1 then
        insertionSort(first, last)
      end
    end
  end
end

---Premiers éléments de std::sort (MSVC) appliqué à idx[0..n−1] avec le comparateur d[a] < d[b].
---Exposé pour les tests ; idx est trié en place sur [0, k).
---@param idx ffi.cdata*  int32_t[n]
---@param d ffi.cdata*    float[n] (ou double[n])
---@param n integer
---@param k integer       nombre de premiers rangs voulus (n pour un tri complet)
function M.msvcSortPrefix(idx, d, n, k)
  A, D, KLIM = idx, d, k
  introsort(n)
  A, D = nil, nil
end

---Construit les octets de la grille (tout ce qui suit le drapeau hasGrid), variante imbriquée.
---Une grille d'origine périmée ou plate peut différer de la grille reconstruite.
---@param doc spline.Doc
---@return string?, grid.Error?
function M.build(doc)
  local L, e = M.layout(doc)
  if not L then
    return nil, e
  end
  local n, pts, K = doc.n, doc.points, M.K
  local KK = math.min(K + 1, n) -- un rang de plus pour voir une égalité au 10e rang
  local nx, nz = L.nx, L.nz

  local px = ffi.new('double[?]', n)
  local pz = ffi.new('double[?]', n)
  for i = 0, n - 1 do
    px[i], pz[i] = pts[i].x, pts[i].z
  end
  local cxs = ffi.new('double[?]', nx + 1)
  local czs = ffi.new('double[?]', nz + 1)
  for i = 0, nx - 1 do
    cxs[i] = f32(f32(L.minX + i * M.STEP) + M.STEP / 2)
  end
  for j = 0, nz - 1 do
    czs[j] = f32(f32(L.minZ + j * M.STEP) + M.STEP / 2)
  end

  local tree = buildTree(px, pz, n)
  local perm, tlo, thi, tleaf = tree.perm, tree.lo, tree.hi, tree.leaf
  local bx0, bx1, bz0, bz1 = tree.bx0, tree.bx1, tree.bz0, tree.bz1
  -- Coordonnées rangées dans l'ordre des feuilles (lecture contiguë).
  local lx = ffi.new('double[?]', n)
  local lz = ffi.new('double[?]', n)
  for t = 0, n - 1 do
    lx[t], lz[t] = px[perm[t]], pz[perm[t]]
  end
  -- Cellules à égalité : f32(dx·dx) ne dépend que de la colonne, calculé une fois par colonne concernée.
  local dxx = ffi.new('double[?]', n)
  local dxxCol = -1
  local stNode = ffi.new('int32_t[?]', 128)
  local stD2 = ffi.new('double[?]', 128) -- carré de la distance du centre à la boîte du nœud empilé
  local bd = ffi.new('double[?]', KK)
  local bi = ffi.new('int32_t[?]', KK)
  local seed = ffi.new('int32_t[?]', KK) -- 11 voisins de la cellule précédente : amorce la recherche
  local colSeed = ffi.new('int32_t[?]', KK) -- ceux de la première cellule de la colonne précédente
  local nSeed, nColSeed = 0, 0
  local mark = ffi.new('int32_t[?]', n) -- mark[p] == stamp : p déjà proposé pour la cellule courante
  local stamp = 0
  local cnt, worst = 0, huge
  local cx, cz = 0, 0
  -- lim2 : carré de la pire distance gardée, majorée de la marge float32 (filtre en double, sans arrondi float32).
  local lim2

  -- Insère p dans la liste triée (distance, index) des KK plus proches, s'il y a sa place.
  local function offer(p, d)
    if cnt < KK or d < bd[cnt - 1] or (d == bd[cnt - 1] and p < bi[cnt - 1]) then
      local pos = cnt < KK and cnt or KK - 1
      if cnt < KK then
        cnt = cnt + 1
      end
      while pos > 0 and (bd[pos - 1] > d or (bd[pos - 1] == d and bi[pos - 1] > p)) do
        bd[pos], bi[pos] = bd[pos - 1], bi[pos - 1]
        pos = pos - 1
      end
      bd[pos], bi[pos] = d, p
      if cnt == KK then
        worst = bd[KK - 1]
        local l = worst * (1 + PRUNE_SLACK)
        lim2 = l * l
      end
    end
  end
  -- Carré de la distance du centre (cx, cz) à la boîte du nœud (0 si le centre est dedans).
  local function boxD2(node)
    local ex, ez = 0, 0
    if cx < bx0[node] then
      ex = bx0[node] - cx
    elseif cx > bx1[node] then
      ex = cx - bx1[node]
    end
    if cz < bz0[node] then
      ez = bz0[node] - cz
    elseif cz > bz1[node] then
      ez = cz - bz1[node]
    end
    return ex * ex + ez * ez
  end
  local allIdx = ffi.new('int32_t[?]', n)
  local allD = ffi.new('float[?]', n)

  local buf = ffi.new('uint8_t[?]', L.bytes)
  local fp = ffi.cast('float*', buf)
  local ip = ffi.cast('int32_t*', buf)
  fp[0], fp[1], fp[2] = L.maxX, 0, L.maxZ
  fp[3], fp[4], fp[5] = L.minX, 0, L.minZ
  ip[6], fp[7], ip[8] = K, M.STEP, nx
  local w = 9
  local work = 0

  for i = 0, nx - 1 do
    ip[w] = nz
    w = w + 1
    cx = cxs[i]
    for j = 0, nz - 1 do
      cz = czs[j]
      -- 11 plus proches par (distance float32, index). Amorce : voisins de la cellule précédente (liste vite
      -- serrée). Puis kd-tree, chaque nœud borné par la distance du centre à sa boîte serrée ;
      -- un nœud n'est écarté que si cette borne dépasse nettement la pire distance gardée (marge float32 sûre).
      cnt, worst, lim2 = 0, huge, huge
      stamp = stamp + 1
      if j == 0 then
        nSeed = nColSeed
        ffi.copy(seed, colSeed, 4 * nColSeed)
      end
      for s = 0, nSeed - 1 do
        local p = seed[s]
        mark[p] = stamp
        offer(p, dist(px[p], pz[p], cx, cz))
      end
      local sp = 1
      stNode[0], stD2[0] = 0, boxD2(0)
      while sp > 0 do
        sp = sp - 1
        local node = stNode[sp]
        if stD2[sp] <= lim2 then
          if tleaf[node] then
            for t = tlo[node], thi[node] - 1 do
              local x, z = lx[t] - cx, lz[t] - cz
              -- Distance vraie > pire × (1 + marge) ⇒ distance float32 > pire : le point ne peut pas entrer.
              if x * x + z * z <= lim2 then
                local p = perm[t]
                if mark[p] ~= stamp then
                  offer(p, dist(lx[t], lz[t], cx, cz))
                end
              end
            end
          else
            local l, r = 2 * node + 1, 2 * node + 2
            local dl, dr = boxD2(l), boxD2(r)
            -- Le plus proche est dépilé en premier.
            if dl <= dr then
              stNode[sp], stD2[sp], stNode[sp + 1], stD2[sp + 1] = r, dr, l, dl
            else
              stNode[sp], stD2[sp], stNode[sp + 1], stD2[sp + 1] = l, dl, r, dr
            end
            sp = sp + 2
          end
        end
      end
      for s = 0, cnt - 1 do
        seed[s] = bi[s]
      end
      nSeed = cnt
      if j == 0 then
        ffi.copy(colSeed, seed, 4 * cnt)
        nColSeed = cnt
      end
      local tie = false
      for t = 0, math.min(K, cnt - 1) - 1 do
        if bd[t] == bd[t + 1] then
          tie = true
          break
        end
      end
      ip[w] = K
      if tie then
        -- Égalité dans les 11 premiers rangs : l'ordre dépend de std::sort sur les N points (règle 4).
        if dxxCol ~= i then
          for p = 0, n - 1 do
            local dx = f32(px[p] - cx)
            dxx[p] = f32(dx * dx)
          end
          dxxCol = i
        end
        -- Même calcul que dist(), terme en x repris du cache de colonne.
        for p = 0, n - 1 do
          allIdx[p] = p
          local dz = f32(pz[p] - cz)
          allD[p] = f32(sqrt(f32(dxx[p] + f32(dz * dz))))
        end
        M.msvcSortPrefix(allIdx, allD, n, K)
        for t = 0, K - 1 do
          ip[w + 1 + t] = allIdx[t]
        end
        work = work + n
      else
        for t = 0, K - 1 do
          ip[w + 1 + t] = bi[t]
        end
        work = work + 1
      end
      w = w + 1 + K
      if work >= M.YIELD_EVERY then
        work = 0
        platform.yield()
      end
    end
  end
  assert(w * 4 == L.bytes, 'grid.build : taille écrite incohérente')
  return ffi.string(buf, L.bytes)
end

return M
