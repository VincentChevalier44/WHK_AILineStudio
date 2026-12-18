-- Fond de la carte 2D (PDR §10.2b, v1.2) : surfaces du modèle physique du circuit, vues de dessus, classées en
-- route, vibreurs, dégagement vert, herbe, bac à sable, autre. Pur : entrée = index des triangles physiques déjà lu
-- pour les bords réels (track_edges.buildIndex, lecture seule), sortie = triangles 2D en tableaux FFI, dans l'ordre
-- de dessin, et grille pour ne repeindre que la zone visible. Le dessin est dans src/ui/surface_map.lua.
--
-- Classement (calibré le 18/12/2026 sur les 242 clés des 212 surfaces.ini installés) : d'abord le nom de la clé,
-- ensuite ses valeurs physiques ; une clé que rien ne classe va en « autre » (couleur neutre), jamais devinée.
--
-- Deux couches (retour de l'utilisateur en jeu, 18/12/2026, maquettes WHK-2D) :
--   * nette : route, vibreurs, dégagements verts, sable (à HALO_EXTENT_M au plus de la ligne), autres surfaces ;
--   * douce : l'herbe. Ses contours dans le modèle physique sont en marches de 1 à 2 m (maillage du terrain) : elle
--     n'est donc pas tirée du modèle mais d'une bande (« halo ») qui suit le circuit et ses dégagements, en disques
--     le long de la ligne d'origine. Le dessin adoucit cette couche (flou).
--
-- Vibreurs : chaque triangle est découpé en bandes de STRIPE_M le long de la ligne d'origine (abscisse projetée,
-- linéaire sur le triangle), rouge et blanc alternés. La forme du vibreur reste exacte : les bandes sont prises à
-- l'intérieur du triangle (découpe d'un polygone convexe par deux droites d'abscisse).
local ffi = require('ffi')
local platform = require('src/core/platform')

local M = {}

M.STRIPE_M = 1.0 -- m, longueur d'une bande de vibreur
M.MAX_STRIPES = 200 -- bandes par triangle au plus : au-delà (projection ambiguë), vibreur rouge uni
M.CELL_M = 64 -- m, côté des cases de la grille de dessin
M.BIG_CELLS = 64 -- cases : un triangle plus grand va dans la liste toujours dessinée
M.SAND_DAMPING_MIN = 0.05 -- amortissement à partir duquel une surface inconnue est un bac à sable
M.GRASS_FRICTION_MAX = 0.75 -- friction sous laquelle une surface inconnue est de l'herbe
M.ROAD_FRICTION_MIN = 0.85 -- friction à partir de laquelle une surface inconnue est de la route
M.YIELD_EVERY = 4000 -- triangles traités entre deux points de reprise
M.HALO_BIN_M = 4 -- m, pas des disques du halo le long de la ligne
M.HALO_EXTENT_M = 60 -- m, écart latéral au-delà duquel une surface n'élargit plus le halo (ni le sable dessiné)
M.HALO_OVERHANG_M = 25 -- m, débord pris en compte au-delà de HALO_EXTENT_M (sommets d'un triangle gardé)
M.HALO_DEFAULT_M = 8 -- m, demi-largeur prise là où aucune surface n'est mesurée
M.HALO_SMOOTH_BINS = 2 -- pas voisins pris en compte de chaque côté (bande sans à-coups)
M.HALO_BAND_M = 22 -- m, largeur de l'herbe au-delà des surfaces (dégradé vers le fond)
M.HEIGHT_CELL_M = 32 -- m, cases de la grille des hauteurs (coupe de la vue réelle au-dessus de la piste)
M.HALO_ROAD_EVERY = 4 -- un triangle de route sur 4 mesuré pour le halo (maillage dense ; coût de la projection)

-- Couleurs (indices) dans l'ordre de dessin. kerbWhite suit kerbRed : les deux sont des vibreurs.
M.COLORS = { 'grass', 'sand', 'other', 'green', 'road', 'kerbRed', 'kerbWhite' }
local ORDER = {}
for i, name in ipairs(M.COLORS) do
  ORDER[name] = i
end
M.ORDER = ORDER

-- Motifs de nom, essayés dans cet ordre (un vibreur « CUTKRB » reste un vibreur, « GRASPHALT » est de la route).
local KERB = { 'KERB', 'CURB', 'KURB', 'CRB', 'KRB', 'RUMBLE', 'RMBL' }
local SAND = { 'SAND', 'GRAVEL', 'GRV' }
local GREEN = { 'GREEN', 'CARPET', 'TURF' }
local GRASS = { 'GRASS', 'GRS', 'GRA' }

local function has(name, list)
  for _, p in ipairs(list) do
    if name:find(p, 1, true) then
      return true
    end
  end
  return false
end

---Catégorie d'une clé de surface : 'kerb', 'sand', 'green', 'grass', 'road' ou 'other'.
---@param key string
---@param props {friction:number?, damping:number?}?
---@return string
function M.classify(key, props)
  local k = tostring(key or ''):upper()
  if has(k, KERB) then
    return 'kerb'
  elseif has(k, SAND) then
    return 'sand'
  elseif has(k, GREEN) then
    return 'green'
  elseif has(k, GRASS) and not k:find('ASPH', 1, true) then
    return 'grass'
  end
  props = props or {}
  local f, d = tonumber(props.friction), tonumber(props.damping) or 0
  if d >= M.SAND_DAMPING_MIN then
    return 'sand'
  elseif f and f < M.GRASS_FRICTION_MAX then
    return 'grass'
  elseif f and f >= M.ROAD_FRICTION_MIN then
    return 'road'
  end
  return 'other'
end

-- Tampon FFI extensible de triangles 2D (6 flottants) et de leur couleur.
local function buffer()
  return { n = 0, cap = 0, X = nil, C = nil }
end

local function push(b, ax, az, bx, bz, cx, cz, col)
  if b.n == b.cap then
    local cap = math.max(1024, b.cap * 2)
    local X, C = ffi.new('float[?]', cap * 6), ffi.new('uint8_t[?]', cap)
    if b.n > 0 then
      ffi.copy(X, b.X, b.n * 6 * 4)
      ffi.copy(C, b.C, b.n)
    end
    b.X, b.C, b.cap = X, C, cap
  end
  local o = b.n * 6
  b.X[o], b.X[o + 1], b.X[o + 2], b.X[o + 3], b.X[o + 4], b.X[o + 5] = ax, az, bx, bz, cx, cz
  b.C[b.n] = col
  b.n = b.n + 1
end

-- Découpe du polygone { {x, z, s}… } par s ≥ lo (keepAbove) ou s ≤ hi (Sutherland–Hodgman, un demi-plan).
local function clip(poly, v, above)
  local out = {}
  local m = #poly
  for i = 1, m do
    local a, b = poly[i], poly[i % m + 1]
    local ina = above and a[3] >= v or (not above and a[3] <= v)
    local inb = above and b[3] >= v or (not above and b[3] <= v)
    if ina then
      out[#out + 1] = a
    end
    if ina ~= inb then
      local t = (v - a[3]) / (b[3] - a[3])
      out[#out + 1] = { a[1] + t * (b[1] - a[1]), a[2] + t * (b[2] - a[2]), v }
    end
  end
  return out
end

-- Bandes d'un triangle de vibreur, poussées dans le tampon de leur couleur.
local function stripes(bufs, ax, az, sa, bx, bz, sb, cx, cz, sc, L)
  local smin, smax = math.min(sa, sb, sc), math.max(sa, sb, sc)
  local k0, k1 = math.floor(smin / L), math.floor(smax / L)
  local red, white = ORDER.kerbRed, ORDER.kerbWhite
  if k1 - k0 > M.MAX_STRIPES or smin ~= smin or smax ~= smax then
    push(bufs[red], ax, az, bx, bz, cx, cz, red)
    return
  end
  local tri = { { ax, az, sa }, { bx, bz, sb }, { cx, cz, sc } }
  for k = k0, k1 do
    local poly = tri
    if k > k0 then
      poly = clip(poly, k * L, true)
    end
    if k < k1 and #poly >= 3 then
      poly = clip(poly, (k + 1) * L, false)
    end
    if #poly >= 3 then
      local col = (k % 2 == 0) and red or white
      local p1 = poly[1]
      for j = 2, #poly - 1 do
        local p2, p3 = poly[j], poly[j + 1]
        push(bufs[col], p1[1], p1[2], p2[1], p2[2], p3[1], p3[2], col)
      end
    end
  end
end

---@class track_surfaces.Map
---@field n integer              -- triangles
---@field X ffi.cdata*           -- float[n * 6] : ax, az, bx, bz, cx, cz (monde, m)
---@field C ffi.cdata*           -- uint8_t[n] : indice dans M.COLORS
---@field x0 number
---@field z0 number
---@field x1 number
---@field z1 number
---@field cells table<integer, integer[]>   -- triangles par case (ordre de dessin)
---@field big integer[]          -- triangles trop grands pour la grille
---@field counts table<string, integer>     -- triangles par couleur (grass : vus, non dessinés)
---@field halo {n:integer, X:ffi.cdata*}    -- disques du halo d'herbe : x, z, rayon (m), sans la bande
---@field softBox number[]                  -- emprise de la couche douce { x0, z0, x1, z1 }
---@field heights {cell:number, hi:table, lo:table, any:table}  -- hauteurs par case (cellKey) : piste, bas, toutes

---Hauteurs d'une zone : haut des surfaces de piste (à défaut, de toutes les surfaces) et bas, ou nil s'il n'y a
---aucune surface dans la zone (élargie d'une case).
---@param map track_surfaces.Map
---@return number? top, number? bottom
function M.heightRange(map, x0, z0, x1, z1)
  local h = map.heights
  if not h then
    return nil
  end
  local c = h.cell
  local top, any, bot = -math.huge, -math.huge, math.huge
  for ix = math.floor(x0 / c) - 1, math.floor(x1 / c) + 1 do
    for iz = math.floor(z0 / c) - 1, math.floor(z1 / c) + 1 do
      local k = M.cellKey(ix, iz)
      if h.any[k] then
        any = math.max(any, h.any[k])
        bot = math.min(bot, h.lo[k])
        if h.hi[k] then
          top = math.max(top, h.hi[k])
        end
      end
    end
  end
  if any == -math.huge then
    return nil
  end
  return (top > -math.huge) and top or any, bot
end

local function cellKey(ix, iz)
  return ix * 1000003 + iz
end
M.cellKey = cellKey

---Construit le fond de carte à partir de l'index des triangles physiques.
---@param index table         -- track_edges.buildIndex : P (float[n*9]), kid, names, n
---@param keys table<string, {friction:number?, damping:number?}>   -- track_edges.surfaceKeys
---@param line geometry.Line? -- ligne d'origine (abscisse des bandes de vibreurs) ; nil : vibreurs rouges unis
---@return track_surfaces.Map
function M.build(index, keys, line)
  local cls = {}
  for id, name in ipairs(index.names or {}) do
    cls[id] = M.classify(name, keys and keys[name])
  end
  local bufs = {}
  for i = 1, #M.COLORS do
    bufs[i] = buffer()
  end
  local P, kid = index.P, index.kid
  local total = line and line.total or 0
  local function sOf(x, z)
    local pr = line:project(x, z)
    return pr and pr.s or 0 / 0
  end
  local seen = { grass = 0 }
  -- Hauteurs par case : surfaces de piste (hors herbe) et toutes surfaces.
  local hc = M.HEIGHT_CELL_M
  local hHi, hLo, hAny = {}, {}, {}
  -- (gx, gz) : centre du triangle ; ay, by, cy : hauteurs de ses sommets.
  local function height(gx, gz, ay, by, cy, grass)
    local key = cellKey(math.floor(gx / hc), math.floor(gz / hc))
    local top, bot = math.max(ay, by, cy), math.min(ay, by, cy)
    if not (top == top and bot == bot) then
      return
    end
    hLo[key] = math.min(hLo[key] or math.huge, bot)
    hAny[key] = math.max(hAny[key] or -math.huge, top)
    if not grass then
      hHi[key] = math.max(hHi[key] or -math.huge, top)
    end
  end
  -- Étendue latérale des surfaces par pas de HALO_BIN_M (halo d'herbe).
  local nbins = (line and total > 0) and math.max(1, math.ceil(total / M.HALO_BIN_M)) or 0
  local lo, hi = {}, {}
  local EXT = M.HALO_EXTENT_M
  -- Renvoie l'écart latéral du centre du triangle (nil sans ligne) et élargit le pas où il tombe.
  local function extent(ax, az, bx, bz, cx, cz)
    if nbins == 0 then
      return nil
    end
    local gx, gz = (ax + bx + cx) / 3, (az + bz + cz) / 3
    local pr = line:project(gx, gz)
    if not pr then
      return nil
    end
    local lat = pr.lateral
    if math.abs(lat) > EXT then
      return lat
    end
    -- Écart latéral des sommets : celui du centre plus leur décalage sur la normale gauche.
    local nx, nz = line:leftNormal(pr.i)
    local la = lat + (ax - gx) * nx + (az - gz) * nz
    local lb = lat + (bx - gx) * nx + (bz - gz) * nz
    local lc = lat + (cx - gx) * nx + (cz - gz) * nz
    local lim = EXT + M.HALO_OVERHANG_M
    local mn = math.max(-lim, math.min(la, lb, lc))
    local mx = math.min(lim, math.max(la, lb, lc))
    local b = math.floor(pr.s / M.HALO_BIN_M) % nbins
    lo[b] = math.min(lo[b] or 0, mn)
    hi[b] = math.max(hi[b] or 0, mx)
    return lat
  end
  for t = 0, (index.n or 0) - 1 do
    local o = t * 9
    local ax, az, bx, bz, cx, cz = P[o], P[o + 2], P[o + 3], P[o + 5], P[o + 6], P[o + 8]
    local ok = ax == ax and az == az and bx == bx and bz == bz and cx == cx and cz == cz
    local c = cls[kid[t]]
    if ok and c then
      height((ax + bx + cx) / 3, (az + bz + cz) / 3, P[o + 1], P[o + 4], P[o + 7], c == 'grass')
      if c == 'grass' then
        seen.grass = seen.grass + 1
      elseif c == 'sand' then
        local lat = extent(ax, az, bx, bz, cx, cz)
        if not lat or math.abs(lat) <= EXT then
          push(bufs[ORDER.sand], ax, az, bx, bz, cx, cz, ORDER.sand)
        end
      else
        if c ~= 'road' or t % M.HALO_ROAD_EVERY == 0 then
          extent(ax, az, bx, bz, cx, cz)
        end
        if c == 'kerb' then
          if line and total > 0 then
            local sa, sb, sc = sOf(ax, az), sOf(bx, bz), sOf(cx, cz)
            -- Triangle à cheval sur la ligne de départ : abscisses ramenées du même côté.
            local smin, smax = math.min(sa, sb, sc), math.max(sa, sb, sc)
            if smax - smin > total / 2 then
              sa = sa < total / 2 and sa + total or sa
              sb = sb < total / 2 and sb + total or sb
              sc = sc < total / 2 and sc + total or sc
            end
            stripes(bufs, ax, az, sa, bx, bz, sb, cx, cz, sc, M.STRIPE_M)
          else
            push(bufs[ORDER.kerbRed], ax, az, bx, bz, cx, cz, ORDER.kerbRed)
          end
        else
          local col = ORDER[c]
          push(bufs[col], ax, az, bx, bz, cx, cz, col)
        end
      end
    end
    if t % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  -- Halo : un disque par pas, couvrant l'étendue latérale lissée sur les pas voisins.
  local halo = { n = nbins, X = ffi.new('float[?]', math.max(1, nbins * 3)) }
  for b = 0, nbins - 1 do
    local l, h = nil, nil
    for k = -M.HALO_SMOOTH_BINS, M.HALO_SMOOTH_BINS do
      local q = (b + k) % nbins
      if lo[q] then
        l, h = math.min(l or 0, lo[q]), math.max(h or 0, hi[q])
      end
    end
    l, h = l or -M.HALO_DEFAULT_M, h or M.HALO_DEFAULT_M
    local s = math.min(total, (b + 0.5) * M.HALO_BIN_M)
    local px, _, pz = line:pointAt(s)
    local nx, nz = line:leftNormal((line:locate(s)))
    local mid = (l + h) / 2
    halo.X[b * 3], halo.X[b * 3 + 1], halo.X[b * 3 + 2] = px + nx * mid, pz + nz * mid, (h - l) / 2
  end
  -- Concaténation dans l'ordre de dessin.
  local n = 0
  local counts = {}
  for i, b in ipairs(bufs) do
    n = n + b.n
    counts[M.COLORS[i]] = b.n
  end
  local X, C = ffi.new('float[?]', math.max(1, n * 6)), ffi.new('uint8_t[?]', math.max(1, n))
  local off = 0
  for _, b in ipairs(bufs) do
    if b.n > 0 then
      ffi.copy(X + off * 6, b.X, b.n * 6 * 4)
      ffi.copy(C + off, b.C, b.n)
      off = off + b.n
    end
  end
  -- Emprise et grille de dessin.
  local x0, z0, x1, z1 = math.huge, math.huge, -math.huge, -math.huge
  for q = 0, n * 6 - 1, 2 do
    local x, z = X[q], X[q + 1]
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
  local cells, big = {}, {}
  local cell = M.CELL_M
  for t = 0, n - 1 do
    local o = t * 6
    local ix0 = math.floor(math.min(X[o], X[o + 2], X[o + 4]) / cell)
    local ix1 = math.floor(math.max(X[o], X[o + 2], X[o + 4]) / cell)
    local iz0 = math.floor(math.min(X[o + 1], X[o + 3], X[o + 5]) / cell)
    local iz1 = math.floor(math.max(X[o + 1], X[o + 3], X[o + 5]) / cell)
    if (ix1 - ix0 + 1) * (iz1 - iz0 + 1) > M.BIG_CELLS then
      big[#big + 1] = t
    else
      for ix = ix0, ix1 do
        for iz = iz0, iz1 do
          local k = cellKey(ix, iz)
          local list = cells[k]
          if not list then
            list = {}
            cells[k] = list
          end
          list[#list + 1] = t
        end
      end
    end
    if t % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  counts.grass = seen.grass
  -- Emprise de la couche douce : disques du halo élargis de la bande d'herbe.
  local sx0, sz0, sx1, sz1 = x0, z0, x1, z1
  local band = M.HALO_BAND_M
  for b = 0, halo.n - 1 do
    local hx, hz, r = halo.X[b * 3], halo.X[b * 3 + 1], halo.X[b * 3 + 2] + band
    sx0, sz0, sx1, sz1 = math.min(sx0, hx - r), math.min(sz0, hz - r), math.max(sx1, hx + r), math.max(sz1, hz + r)
  end
  return {
    n = n,
    X = X,
    C = C,
    x0 = x0,
    z0 = z0,
    x1 = x1,
    z1 = z1,
    cells = cells,
    big = big,
    counts = counts,
    halo = halo,
    heights = { cell = hc, hi = hHi, lo = hLo, any = hAny },
    softBox = { sx0, sz0, sx1, sz1 },
  }
end

---Triangles dont l'emprise touche le rectangle monde [x0, x1] × [z0, z1], dans l'ordre de dessin, sans doublon.
---@param map track_surfaces.Map
---@return integer[]
function M.query(map, x0, z0, x1, z1)
  local cell = M.CELL_M
  local seen, out = {}, {}
  for _, t in ipairs(map.big) do
    seen[t] = true
    out[#out + 1] = t
  end
  for ix = math.floor(x0 / cell), math.floor(x1 / cell) do
    for iz = math.floor(z0 / cell), math.floor(z1 / cell) do
      local list = map.cells[cellKey(ix, iz)]
      if list then
        for _, t in ipairs(list) do
          if not seen[t] then
            seen[t] = true
            out[#out + 1] = t
          end
        end
      end
    end
  end
  table.sort(out)
  return out
end

return M
