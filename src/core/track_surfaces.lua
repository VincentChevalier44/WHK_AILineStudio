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
M.BIG_CELLS = 64 -- cases : les triangles plus grands sont testés séparément
M.SAND_DAMPING_MIN = 0.05 -- amortissement à partir duquel une surface inconnue est un bac à sable
M.GRASS_FRICTION_MAX = 0.75 -- friction sous laquelle une surface inconnue est de l'herbe
M.ROAD_FRICTION_MIN = 0.85 -- friction à partir de laquelle une surface inconnue est de la route
M.YIELD_EVERY = 32 -- triangles traités entre deux points de reprise
M.HALO_BINS_MAX = 65536 -- borner le fond décoratif même si la trajectoire contient des sauts aberrants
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

-- Pages fixes de 96 Kio. Chaque couleur possède ses pages : le chargement d'un
-- grand circuit n'entraîne plus la recopie répétée des triangles déjà lus.
local PAGE = 4096
local function push(b, ax, az, bx, bz, cx, cz)
  local offset = (b.n % PAGE) * 6
  if offset == 0 then b[#b + 1] = ffi.new('float[?]', PAGE * 6) end
  local x = b[#b]
  x[offset], x[offset + 1], x[offset + 2], x[offset + 3], x[offset + 4], x[offset + 5] = ax, az, bx, bz, cx, cz
  b.n = b.n + 1
end

-- Découpe par un demi-plan. Les trois tampons du chantier sont réutilisés
-- pour chaque bande. Le nombre de coordonnées exclut les sommets précédents.
local function clip(src, count, dst, v, above)
  local n = 0
  for i = 1, count, 3 do
    local j = i + 3 <= count and i + 3 or 1
    local sa, sb = src[i+2], src[j+2]
    local ina = above and sa >= v or (not above and sa <= v)
    local inb = above and sb >= v or (not above and sb <= v)
    local x, z = src[i], src[i+1]
    if ina then
      dst[n+1], dst[n+2], dst[n+3] = x, z, sa
      n = n + 3
    end
    if ina ~= inb then
      local t = (v - sa) / (sb - sa)
      dst[n+1], dst[n+2], dst[n+3] = x + t * (src[j] - x), z + t * (src[j+1] - z), v
      n = n + 3
    end
  end
  return dst, n
end

local function stripes(bufs, work, ax, az, sa, bx, bz, sb, cx, cz, sc, L)
  local red, white = bufs[ORDER.kerbRed], bufs[ORDER.kerbWhite]
  local k0 = math.floor(math.min(sa, sb, sc) / L)
  local k1 = math.floor(math.max(sa, sb, sc) / L)
  -- « not (… <= …) » : un écart NaN (abscisses infinies) passe aussi par le tracé sans bandes.
  if sa ~= sa or sb ~= sb or sc ~= sc or not (k1 - k0 <= M.MAX_STRIPES) then -- luacheck: ignore 581
    push(red, ax, az, bx, bz, cx, cz)
    return
  end
  if k0 == k1 then
    push(k0 % 2 == 0 and red or white, ax, az, bx, bz, cx, cz)
    return
  end
  local tri = work[1]
  tri[1], tri[2], tri[3] = ax, az, sa
  tri[4], tri[5], tri[6] = bx, bz, sb
  tri[7], tri[8], tri[9] = cx, cz, sc
  for offset = 0, k1 - k0 do
    local k = k0 + offset
    local poly, n = tri, 9
    if k > k0 then poly, n = clip(poly, n, work[2], k * L, true) end
    if k < k1 and n >= 9 then poly, n = clip(poly, n, work[3], (k + 1) * L, false) end
    local buf = k % 2 == 0 and red or white
    for j = 4, n - 5, 3 do
      push(buf, poly[1], poly[2], poly[j], poly[j+1], poly[j+3], poly[j+4])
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

local CELL_STRIDE = 1000003
local function cellKey(ix, iz)
  return ix * CELL_STRIDE + iz
end
M.cellKey = cellKey

---Sur les très grandes étendues, ne visiter que les cellules occupées.
---Même marge d'une cellule et même priorité à la chaussée que heightRange.
function M.sparseTileHeights(h, x0, z0, w, height, mpp, tpx)
  if not h or mpp * tpx <= 24 * h.cell then return nil end
  local span, c = mpp * tpx, h.cell
  local nx, nz = math.ceil(w / tpx), math.ceil(height / tpx)
  local function bounds(origin, pixels, count)
    local a, b = {}, {}
    for i = 0, count - 1 do
      local x = origin + (i * tpx) * mpp
      a[i] = math.floor(x / c) - 1
      b[i] = math.floor((x + math.min(tpx, pixels - i * tpx) * mpp) / c) + 1
    end
    return a, b
  end
  local left, right = bounds(x0, w, nx)
  local near, far = bounds(z0, height, nz)
  local out = {}
  for key, y in pairs(h.any) do
    -- Cellules de 32 m et coordonnées du modèle bornées à ±1 000 000 m.
    local ix = math.floor(key / CELL_STRIDE + 0.5)
    local iz = key - ix * CELL_STRIDE
    local tx, tz = math.floor((ix * c - x0) / span), math.floor((iz * c - z0) / span)
    for j = math.max(0, tz - 1), math.min(nz - 1, tz + 1) do
      if iz >= near[j] and iz <= far[j] then
        for i = math.max(0, tx - 1), math.min(nx - 1, tx + 1) do
          if ix >= left[i] and ix <= right[i] then
            local k = j * nx + i
            local r = out[k] or { any = -math.huge, low = math.huge }
            r.any, r.low = math.max(r.any, y), math.min(r.low, h.lo[key])
            if h.hi[key] then r.high = math.max(r.high or -math.huge, h.hi[key]) end
            out[k] = r
          end
        end
      end
    end
  end
  return out
end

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
    bufs[i] = { n = 0 }
  end
  local P, kid = index.P, index.kid
  local total = line and line.total or 0
  if total > 0 and index.n and index.n > 0 and line.prepareProjection then
    line:prepareProjection(platform.yield)
  end
  local projection, work = {}, { {}, {}, {} }
  local normalX, normalZ = {}, {}
  -- Les triangles voisins d'un vibreur partagent leurs sommets. Une collision
  -- du cache entraîne une nouvelle mesure, jamais une approximation.
  local vx, vz, vs = {}, {}, {}
  local function sOf(x, z)
    local i = math.floor(x * 79 + z * 193) % 2048 + 1
    if vx[i] == x and vz[i] == z then return vs[i] end
    local pr = line:project(x, z, M.HALO_EXTENT_M + M.HALO_OVERHANG_M, nil, projection)
    local s = pr and pr.s or 0 / 0
    vx[i], vz[i], vs[i] = x, z, s
    return s
  end
  local seen = { grass = 0 }
  -- Hauteurs par case : surfaces de piste (hors herbe) et toutes surfaces.
  local hc = M.HEIGHT_CELL_M
  local hHi, hLo, hAny = {}, {}, {}
  local bottomY, topY = math.huge, -math.huge
  -- (gx, gz) : centre du triangle ; ay, by, cy : hauteurs de ses sommets.
  local function height(gx, gz, ay, by, cy, grass)
    local key = cellKey(math.floor(gx / hc), math.floor(gz / hc))
    local top, bot = math.max(ay, by, cy), math.min(ay, by, cy)
    if not (top == top and bot == bot) then
      return
    end
    bottomY, topY = math.min(bottomY, bot), math.max(topY, top)
    hLo[key] = math.min(hLo[key] or math.huge, bot)
    hAny[key] = math.max(hAny[key] or -math.huge, top)
    if not grass then
      hHi[key] = math.max(hHi[key] or -math.huge, top)
    end
  end
  -- Étendue latérale des surfaces par pas de HALO_BIN_M (halo d'herbe).
  local bin = math.max(M.HALO_BIN_M, total / M.HALO_BINS_MAX)
  local nbins = total > 0 and math.ceil(total / bin) or 0
  local lo, hi = {}, {}
  local EXT = M.HALO_EXTENT_M
  -- Renvoie l'écart latéral du centre du triangle (nil sans ligne) et élargit le pas où il tombe.
  local function extent(ax, az, bx, bz, cx, cz)
    if nbins == 0 then
      return nil
    end
    local gx, gz = (ax + bx + cx) / 3, (az + bz + cz) / 3
    local pr = line:project(gx, gz, EXT, nil, projection)
    if not pr then
      return math.huge
    end
    local lat = pr.lateral
    if math.abs(lat) > EXT then
      return lat
    end
    -- Écart latéral des sommets : celui du centre plus leur décalage sur la normale gauche.
    local nx, nz = normalX[pr.i], normalZ[pr.i]
    if not nx then
      nx, nz = line:leftNormal(pr.i)
      normalX[pr.i], normalZ[pr.i] = nx, nz
    end
    local la = lat + (ax - gx) * nx + (az - gz) * nz
    local lb = lat + (bx - gx) * nx + (bz - gz) * nz
    local lc = lat + (cx - gx) * nx + (cz - gz) * nz
    local lim = EXT + M.HALO_OVERHANG_M
    local mn = math.max(-lim, math.min(la, lb, lc))
    local mx = math.min(lim, math.max(la, lb, lc))
    local b = math.floor(pr.s / bin)
    b = line.closed and b % nbins or math.min(b, nbins - 1)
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
          push(bufs[ORDER.sand], ax, az, bx, bz, cx, cz)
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
            if line.closed and smax - smin > total / 2 then
              sa = sa < total / 2 and sa + total or sa
              sb = sb < total / 2 and sb + total or sb
              sc = sc < total / 2 and sc + total or sc
            end
            stripes(bufs, work, ax, az, sa, bx, bz, sb, cx, cz, sc, M.STRIPE_M)
          else
            push(bufs[ORDER.kerbRed], ax, az, bx, bz, cx, cz)
          end
        else
          local col = ORDER[c]
          push(bufs[col], ax, az, bx, bz, cx, cz)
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
    if b%128==0 then platform.yield() end
    local l, h = nil, nil
    for k = -M.HALO_SMOOTH_BINS, M.HALO_SMOOTH_BINS do
      local q = line.closed and (b + k) % nbins or (b + k)
      if lo[q] then
        l, h = math.min(l or 0, lo[q]), math.max(h or 0, hi[q])
      end
    end
    l, h = l or -M.HALO_DEFAULT_M, h or M.HALO_DEFAULT_M
    local s = math.min(total, (b + 0.5) * bin)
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
  for color, b in ipairs(bufs) do
    for page = 1, #b do
      local size = math.min(PAGE, b.n - (page - 1) * PAGE)
      ffi.copy(X + off * 6, b[page], size * 24)
      ffi.fill(C + off, size, color)
      b[page] = nil
      off = off + size
      platform.yield()
    end
  end
  -- Emprise et grille de dessin.
  local x0, z0, x1, z1 = math.huge, math.huge, -math.huge, -math.huge
  -- Le classement spatial lit déjà les six coordonnées de chaque triangle.
  local cells, big = {}, {}
  local cell = M.CELL_M
  for t = 0, n - 1 do
    local o = t * 6
    local ax, az, bx, bz, cx, cz = X[o], X[o+1], X[o+2], X[o+3], X[o+4], X[o+5]
    local xmin, xmax = math.min(ax, bx, cx), math.max(ax, bx, cx)
    local zmin, zmax = math.min(az, bz, cz), math.max(az, bz, cz)
    x0, x1 = math.min(x0, xmin), math.max(x1, xmax)
    z0, z1 = math.min(z0, zmin), math.max(z1, zmax)
    local ix0, ix1 = math.floor(xmin / cell), math.floor(xmax / cell)
    local iz0, iz1 = math.floor(zmin / cell), math.floor(zmax / cell)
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
    if t % 512 == 0 then platform.yield() end
  end
  counts.grass = seen.grass
  -- Emprise de la couche douce : disques du halo élargis de la bande d'herbe.
  local sx0, sz0, sx1, sz1 = x0, z0, x1, z1
  local band = M.HALO_BAND_M
  for b = 0, halo.n - 1 do
    if b % 512 == 511 then platform.yield() end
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
    range = bottomY <= topY and { bottomY, topY } or nil,
    softBox = { sx0, sz0, sx1, sz1 },
  }
end

---Triangles dont l'emprise touche le rectangle, dans l'ordre de dessin et sans doublon.
---Le mode compact renvoie des indices int32 à partir de 1 et leur nombre.
function M.query(map, x0, z0, x1, z1, compact)
  local n, X = map.n, map.X
  if n == 0 or not (x0 <= x1 and z0 <= z1) or x1 < map.x0 or x0 > map.x1
    or z1 < map.z0 or z0 > map.z1 then return {}, 0 end
  local cell = M.CELL_M
  local a, b = math.floor(math.max(x0, map.x0) / cell), math.floor(math.max(z0, map.z0) / cell)
  local c, d = math.floor(math.min(x1, map.x1) / cell), math.floor(math.min(z1, map.z1) / cell)
  -- Un octet par triangle, libéré dès la sélection terminée. Les blocs vides sont
  -- sautés sans créer de table de hachage ou trier des centaines de milliers d'indices.
  local pages = math.ceil(n / 256)
  local marks, used = ffi.new('uint8_t[?]', n), ffi.new('uint8_t[?]', pages)
  local count, visits = 0, 0
  local function mark(t)
    if marks[t] == 0 then
      local o = t * 6
      local ax, az, bx, bz, cx, cz = X[o], X[o+1], X[o+2], X[o+3], X[o+4], X[o+5]
      if (ax < x0 and bx < x0 and cx < x0) or (ax > x1 and bx > x1 and cx > x1)
        or (az < z0 and bz < z0 and cz < z0) or (az > z1 and bz > z1 and cz > z1) then
        marks[t] = 2
      else
        marks[t], used[math.floor(t / 256)] = 1, 1
        count = count + 1
      end
    end
    visits = visits + 1
    if visits % 1024 == 0 then platform.yield() end
  end
  if (c - a + 1) * (d - b + 1) > math.min(65536, n) then
    -- Tracé très étendu et peu dense : parcourir les triangles borne le travail.
    for t = 0, n - 1 do mark(t) end
  else
    for _, t in ipairs(map.big) do mark(t) end
    for ix = a, c do
      for iz = b, d do
        local list = map.cells[cellKey(ix, iz)]
        if list then
          for j = 1, #list do mark(list[j]) end
        end
      end
      if (ix - a) % 64 == 63 then platform.yield() end
    end
  end
  local out = compact and ffi.new('int32_t[?]', count + 1) or {}
  local pos = 0
  for page = 0, pages - 1 do
    if used[page] ~= 0 then
      for t = page * 256, math.min(n, (page + 1) * 256) - 1 do
        if marks[t] == 1 then
          pos = pos + 1
          out[pos] = t
        end
      end
    end
    if page % 16 == 15 then platform.yield() end
  end
  return out, count
end

return M
