-- Bords réels de la piste, mesurés sur les maillages physiques du tracé (PDR §7.1, v1.2). Lecture seule.
--
-- 1. Modèles du tracé : FILE= de models_<tracé>.ini, sinon models.ini, sinon <circuit>.kn5. Un modèle placé avec
--    POSITION ou ROTATION non nulle est écarté : la convention de ces champs n'est pas confirmée, et une piste
--    décalée donnerait de faux bords (la vérification de concordance ci-dessous le détecterait de toute façon).
-- 2. Surfaces : clés de system/data/surfaces.ini complétées (et remplacées) par data/surfaces.ini du tracé. Un
--    maillage physique se nomme <chiffres><CLÉ>… : la plus longue clé connue en préfixe donne sa surface.
-- 3. Pour chaque point de la ligne, on avance le long de la normale (à gauche, puis à droite) par pas de STEP_M ;
--    le bord est la première position hors des surfaces « route ». Au point sondé, le triangle retenu est celui dont
--    la hauteur est la plus proche de celle de la ligne (ponts, passages superposés), à MAX_DY_M au plus.
-- 4. Les surfaces « route » diffèrent d'un circuit à l'autre (ROAD seul à Laguna Seca, ASPH* à Donington, vibreurs
--    tantôt inclus tantôt non) : parmi les ensembles candidats, on retient celui qui reproduit le mieux les bords
--    du fichier d'origine sur la partie saine du tour (base « fichier »), utilisable si l'écart médian reste sous
--    QUALITY_MEDIAN_MAX_M.
-- 5. Bords du fichier faux sur tout le tour (constants ou trop étroits, D17) : aucun ensemble ne les reproduit.
--    Base « piste », indépendante du fichier : l'ensemble le plus strict (friction la plus haute, puis piste
--    valide seule) qui porte la ligne (surface sous au moins OWN_MIN_SHARE des points) et donne une mesure des
--    deux bords sur au moins COVER_MIN_SHARE des points. Calibrage (18/12/2026) sur 9 tracés aux bords sains
--    (Nordschleife, Brands Hatch, Laguna Seca, Vallelunga, Red Bull Ring, Monza 66, Donington GP, Slovakiaring
--    rallye 4 m, Trento-Bondone 6 m) : l'ensemble retenu ainsi reproduit les bords du fichier à 0,04–0,21 m près
--    (médiane), comme le choix par le fichier.
-- 6. Tracés à adhérence réduite (pluie, « 80 % grip » : route à 0,7–0,8, vu sur Nordschleife Tourist BTG,
--    18/12/2026) : la route est sous tous les seuils absolus. Seuils ajoutés, relatifs à la friction la plus basse
--    des surfaces qui portent la ligne (au moins LINE_KEY_MIN_SHARE des points), seulement si elle est sous le
--    plus bas des seuils absolus : les tracés ordinaires gardent exactement les mêmes ensembles. Pour ces ensembles
--    seulement, la route qui continue au-delà de RANGE_M (nappes des tracés « freeroam ») compte comme couverte.
local ffi = require('ffi')
local kn5 = require('src/core/kn5_io')
local ini = require('src/core/ini_io')
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local spline = require('src/core/spline_io')

local M = {}
local F = spline.F

M.CELL_M = 4.0 -- m, côté des cases de l'index des triangles
M.STEP_M = 0.1 -- m, pas de sondage le long de la normale
M.RANGE_M = 40.0 -- m, portée du sondage de chaque côté
M.MAX_DY_M = 6.0 -- m, écart de hauteur maximal entre la ligne et la surface sondée
M.FRICTIONS = { 0.85, 0.90, 0.95, 0.97 } -- seuils de friction des ensembles candidats
M.LOW_GRIP_RATIOS = { 0.93, 0.97, 1.0 } -- seuils relatifs ajoutés (× friction de la route sous la ligne)
M.LOW_GRIP_CAP = 1.1 -- plafond relatif des ensembles à adhérence réduite (× friction la plus haute sous la ligne)
M.LINE_KEY_MIN_SHARE = 0.25 -- part des points de la ligne qu'une surface doit porter pour compter comme route
M.SAMPLE_EVERY = 4 -- points : sous-échantillonnage pour le choix de l'ensemble
M.QUALITY_MEDIAN_MAX_M = 0.5 -- m, écart médian maximal avec les bords du fichier sur la partie saine
M.AGREE_M = 0.5 -- m, écart jugé concordant (part des points « à 0,5 m près »)
M.OWN_MIN_SHARE = 0.97 -- part minimale des points de la ligne posés sur l'ensemble (base « piste »)
M.COVER_MIN_SHARE = 0.95 -- part minimale des points où les deux bords sont mesurés (base « piste »)
M.YIELD_EVERY = 8 -- points sondés entre deux points de reprise
M.TRI_BATCH = 4000 -- triangles indexés entre deux points de reprise

---Lit les clés de surfaces (KEY, FRICTION, IS_VALID_TRACK, DAMPING) d'un ou plusieurs surfaces.ini ; les suivants
---remplacent les précédents, clé par clé. DAMPING sert seulement au fond de carte (track_surfaces).
---@param texts string[]
---@return table<string, {friction:number, valid:boolean, damping:number}>
function M.surfaceKeys(texts)
  local keys = {}
  for _, text in ipairs(texts) do
    local doc = ini.parse(text)
    for _, sec in ipairs(ini.sections(doc)) do
      local k = ini.get(doc, sec.name, 'KEY')
      if k and k ~= '' then
        keys[k:upper()] = {
          friction = tonumber(ini.get(doc, sec.name, 'FRICTION') or '') or 0,
          valid = (tonumber(ini.get(doc, sec.name, 'IS_VALID_TRACK') or '') or 0) ~= 0,
          damping = tonumber(ini.get(doc, sec.name, 'DAMPING') or '') or 0,
        }
      end
    end
  end
  return keys
end

---Fonction nom de maillage → clé de surface (nil si le maillage n'est pas physique).
---@param keys table<string, table>
---@return fun(name:string):string?
function M.keyMatcher(keys)
  local list = {}
  for k in pairs(keys) do
    list[#list + 1] = k
  end
  table.sort(list, function(a, b)
    return #a > #b
  end)
  return function(name)
    local rest = name:match('^%d+(.*)$')
    if not rest or rest == '' then
      return nil
    end
    for _, k in ipairs(list) do
      if rest:sub(1, #k) == k then
        return k
      end
    end
    return nil
  end
end

local function zero(v)
  if not v then
    return true
  end
  for part in v:gmatch('[^,]+') do
    local x = tonumber(part)
    if not x or x ~= 0 then
      return false
    end
  end
  return true
end

---Modèles .kn5 du tracé, chemins absolus, et ceux écartés pour décalage.
---@param circuitDir string
---@param circuit string
---@param layout string   -- '' : tracé à la racine
---@return string[] files, string[] skipped
function M.modelFiles(circuitDir, circuit, layout)
  local candidates = {}
  if layout ~= '' then
    candidates[#candidates + 1] = paths.join(circuitDir, 'models_' .. layout .. '.ini')
  end
  candidates[#candidates + 1] = paths.join(circuitDir, 'models.ini')
  for _, p in ipairs(candidates) do
    local text = p and platform.readFile(p)
    if text then
      local doc = ini.parse(text)
      local files, skipped = {}, {}
      for _, sec in ipairs(ini.sections(doc)) do
        local f = ini.get(doc, sec.name, 'FILE')
        local fp = f and f ~= '' and paths.checkSegment(f) and paths.join(circuitDir, f)
        if fp then
          if zero(ini.get(doc, sec.name, 'POSITION')) and zero(ini.get(doc, sec.name, 'ROTATION')) then
            files[#files + 1] = fp
          else
            skipped[#skipped + 1] = f
          end
        end
      end
      return files, skipped
    end
  end
  local main = paths.join(circuitDir, circuit .. '.kn5')
  return main and { main } or {}, {}
end

-- Index spatial des triangles : positions dans un tableau float, cases de CELL_M (clé numérique).
local function cellKey(gx, gz)
  return (gx + 1048576) * 2097152 + (gz + 1048576)
end

-- Cases couvertes par le triangle t (rectangle englobant), appel de fn(clé de case) pour chacune.
local function eachCell(P, t, fn)
  local C = M.CELL_M
  local o = t * 9
  local x0 = math.floor(math.min(P[o], P[o + 3], P[o + 6]) / C)
  local x1 = math.floor(math.max(P[o], P[o + 3], P[o + 6]) / C)
  local z0 = math.floor(math.min(P[o + 2], P[o + 5], P[o + 8]) / C)
  local z1 = math.floor(math.max(P[o + 2], P[o + 5], P[o + 8]) / C)
  for gx = x0, x1 do
    for gz = z0, z1 do
      fn(cellKey(gx, gz))
    end
  end
end

---Construit l'index des triangles physiques (hors murs). Stockage compact (tableaux FFI) : positions, numéro de
---surface par triangle, et listes de triangles par case mises bout à bout (début et nombre par case).
---@param meshes {name:string, key:string, mesh:kn5.Mesh}[]
---@return table index
function M.buildIndex(meshes)
  local nt = 0
  for _, m in ipairs(meshes) do
    nt = nt + math.floor(m.mesh.nIdx / 3)
  end
  local P = ffi.new('float[?]', math.max(1, nt * 9))
  local kid = ffi.new('uint16_t[?]', math.max(1, nt))
  local names, nameId = {}, {}
  local t = 0
  for _, m in ipairs(meshes) do
    local id = nameId[m.key]
    if not id then
      names[#names + 1] = m.key
      id = #names
      nameId[m.key] = id
    end
    local v, idx = m.mesh.v, m.mesh.idx
    for q = 0, m.mesh.nIdx - 3, 3 do
      local a, b, c = v[idx[q]], v[idx[q + 1]], v[idx[q + 2]]
      local o = t * 9
      P[o], P[o + 1], P[o + 2] = a.x, a.y, a.z
      P[o + 3], P[o + 4], P[o + 5] = b.x, b.y, b.z
      P[o + 6], P[o + 7], P[o + 8] = c.x, c.y, c.z
      kid[t] = id
      t = t + 1
      if t % M.TRI_BATCH == 0 then
        platform.yield()
      end
    end
    platform.yield()
  end
  -- Deux passes : nombre de triangles par case, puis remplissage.
  local count = {}
  local total = 0
  for q = 0, t - 1 do
    eachCell(P, q, function(ck)
      count[ck] = (count[ck] or 0) + 1
      total = total + 1
    end)
    if q % M.TRI_BATCH == 0 then
      platform.yield()
    end
  end
  local start, fill = {}, {}
  local off = 0
  for ck, c in pairs(count) do
    start[ck] = off
    fill[ck] = off
    off = off + c
  end
  local list = ffi.new('int32_t[?]', math.max(1, total))
  for q = 0, t - 1 do
    eachCell(P, q, function(ck)
      list[fill[ck]] = q
      fill[ck] = fill[ck] + 1
    end)
    if q % M.TRI_BATCH == 0 then
      platform.yield()
    end
  end
  return { P = P, kid = kid, names = names, start = start, count = count, list = list, n = t }
end

---Surface sous le point (x, z), à la hauteur la plus proche de y (nil : aucune surface à MAX_DY_M), et la
---hauteur de cette surface au point.
---@param index table
---@return string? key
---@return number? height
function M.surfaceAt(index, x, y, z)
  local ck = cellKey(math.floor(x / M.CELL_M), math.floor(z / M.CELL_M))
  local first = index.start[ck]
  if not first then
    return nil
  end
  local P, L = index.P, index.list
  local best, bd, bh = nil, M.MAX_DY_M, nil
  for k = first, first + index.count[ck] - 1 do
    local t = L[k]
    local o = t * 9
    local ax, ay, az = P[o], P[o + 1], P[o + 2]
    local bx, by, bz = P[o + 3], P[o + 4], P[o + 5]
    local cx, cy, cz = P[o + 6], P[o + 7], P[o + 8]
    local d = (bz - cz) * (ax - cx) + (cx - bx) * (az - cz)
    if d > 1e-9 or d < -1e-9 then
      local l1 = ((bz - cz) * (x - cx) + (cx - bx) * (z - cz)) / d
      local l2 = ((cz - az) * (x - cx) + (ax - cx) * (z - cz)) / d
      local l3 = 1 - l1 - l2
      if l1 >= -1e-6 and l2 >= -1e-6 and l3 >= -1e-6 then
        local h = l1 * ay + l2 * by + l3 * cy
        local dy = math.abs(h - y)
        if dy < bd then
          best, bd, bh = t, dy, h
        end
      end
    end
  end
  if not best then
    return nil
  end
  return index.names[index.kid[best]], bh
end

---Ensembles candidats de surfaces « route » (murs exclus), du plus large au plus strict.
---@param keys table<string, {friction:number, valid:boolean}>
---@param lineFloor number?  -- friction la plus basse des surfaces qui portent la ligne (adhérence réduite)
---@return {friction:number, validOnly:boolean, set:table<string, boolean>}[]
function M.candidates(keys, lineFloor, lineCeil)
  local out = {}
  local frictions, caps = {}, {}
  if lineFloor and lineFloor > 0 and lineFloor < M.FRICTIONS[1] then
    for _, r in ipairs(M.LOW_GRIP_RATIOS) do
      local f = lineFloor * r
      if f < M.FRICTIONS[1] then
        frictions[#frictions + 1] = f
        -- Adhérence réduite : surfaces bien plus adhérentes que la route (stands, zones de demi-tour, hors-piste
        -- non modifiés par la météo du tracé) écartées ; plafond relatif à la route la plus adhérente sous la ligne.
        caps[#frictions] = (lineCeil or lineFloor) * M.LOW_GRIP_CAP
      end
    end
  end
  for _, f in ipairs(M.FRICTIONS) do
    frictions[#frictions + 1] = f
  end
  for fi, fmin in ipairs(frictions) do
    local cap = caps[fi] or math.huge
    local lowGrip = caps[fi] ~= nil
    for _, validOnly in ipairs({ false, true }) do
      local set, any = {}, false
      for k, s in pairs(keys) do
        if k ~= 'WALL' and s.friction >= fmin and s.friction <= cap and (s.valid or not validOnly) then
          set[k] = true
          any = true
        end
      end
      if any then
        out[#out + 1] = { friction = fmin, validOnly = validOnly, set = set, lowGrip = lowGrip }
      end
    end
  end
  return out
end

-- Surfaces rencontrées le long d'un rayon, arrêté à la première hors de `broad`, codées par plages
-- { clé, nombre de pas } (2 à 4 plages d'habitude : peu de mémoire même sur 13 000 points). full = la route
-- continue jusqu'à la portée du sondage (pas de bord mesurable).
local function probe(index, broad, x, y, z, dx, dz)
  local ray = { n = 0, full = true }
  local steps = math.floor(M.RANGE_M / M.STEP_M)
  local last
  for k = 0, steps - 1 do
    local t = k * M.STEP_M
    local key = M.surfaceAt(index, x + dx * t, y, z + dz * t)
    if not key or not broad[key] then
      ray.full = false
      break
    end
    if key == last then
      ray[ray.n * 2] = ray[ray.n * 2] + 1
    else
      ray.n = ray.n + 1
      ray[ray.n * 2 - 1], ray[ray.n * 2] = key, 1
      last = key
    end
  end
  return ray
end

-- Distance au bord pour un ensemble : longueur des plages consécutives sur la route depuis le point (nil si le
-- point n'est sur aucune surface candidate, ou si la route continue jusqu'à la portée du sondage). Un point posé sur
-- une surface hors de l'ensemble mais candidate (ligne qui coupe un vibreur, cas de Donington à l'entrée de
-- Fogarty) compte cette surface comme route pour ce point : le bord mesuré est alors celui du vibreur.
local function edgeFor(ray, set)
  if ray.n == 0 then
    return nil
  end
  local own = ray[1]
  local count = 0
  for j = 1, ray.n do
    local key = ray[j * 2 - 1]
    if not (set[key] or key == own) then
      return count * M.STEP_M
    end
    count = count + ray[j * 2]
  end
  if ray.full then
    return nil
  end
  return count * M.STEP_M
end

---Mesure par rayon : distances aux bords gauche et droit au point (x, y, z), normale gauche (nx, nz).
---@param re table   -- résultat de M.compute
---@return number? left, number? right
function M.measureAt(re, x, y, z, nx, nz)
  local rl = probe(re.index, re.broad, x, y, z, nx, nz)
  local rr = probe(re.index, re.broad, x, y, z, -nx, -nz)
  return edgeFor(rl, re.set), edgeFor(rr, re.set)
end

local function median(t)
  if #t == 0 then
    return nil
  end
  table.sort(t)
  return t[math.floor(#t / 2) + 1]
end

---Charge les maillages physiques et choisit l'ensemble de surfaces d'après la ligne d'origine.
---@param opts {circuitDir:string, circuit:string, layout:string, layoutDir:string, acRoot:string?}
---@param origin geometry.Line      -- fast_lane d'origine (bords du fichier)
---@param excluded fun(i:integer):boolean?  -- points à écarter de la comparaison (passages D15)
---@param job jobs.Job?
---@return table? result
---@return table? err   -- { key, params }
function M.compute(opts, origin, excluded, job)
  local function report(f, key)
    if job then
      job:report(f, key)
    end
  end
  report(0.02, 'edges.job.models')
  local texts = {}
  if opts.acRoot then
    local sys = paths.join(opts.acRoot, 'system', 'data', 'surfaces.ini')
    texts[#texts + 1] = sys and platform.readFile(sys) or nil
  end
  local trackSurf = paths.join(opts.layoutDir, 'data', 'surfaces.ini')
  local tt = trackSurf and platform.readFile(trackSurf)
  if tt then
    texts[#texts + 1] = tt
  end
  local keys = M.surfaceKeys(texts)
  if next(keys) == nil then
    return nil, { key = 'edges.err.noSurfaces' }
  end
  local match = M.keyMatcher(keys)
  local files, skipped = M.modelFiles(opts.circuitDir, opts.circuit, opts.layout)
  local meshes = {}
  for _, f in ipairs(files) do
    local res = kn5.load(f, function(name)
      local k = match(name)
      return k ~= nil and k ~= 'WALL'
    end)
    -- Un modèle illisible est ignoré : la concordance avec les bords du fichier tranchera.
    if res then
      for _, m in ipairs(res.meshes) do
        meshes[#meshes + 1] = { name = m.name, key = match(m.name), mesh = m }
      end
    end
  end
  if #meshes == 0 then
    return nil, { key = 'edges.err.noPhysics' }
  end
  report(0.1, 'edges.job.index')
  local index = M.buildIndex(meshes)
  -- Surfaces qui portent la ligne : friction la plus basse parmi celles d'au moins LINE_KEY_MIN_SHARE des points.
  local onLine, sampled = {}, 0
  for i = 0, origin.n - 1, M.SAMPLE_EVERY do
    local x, y, z = origin:pos(i)
    local k = M.surfaceAt(index, x, y, z)
    sampled = sampled + 1
    if k and keys[k] then
      onLine[k] = (onLine[k] or 0) + 1
    end
  end
  local lineFloor, lineCeil
  local lineKeys = {}
  for k, c in pairs(onLine) do
    if k ~= 'WALL' and c >= M.LINE_KEY_MIN_SHARE * sampled then
      lineKeys[k] = true
      local f = keys[k].friction
      lineFloor = lineFloor and math.min(lineFloor, f) or f
      lineCeil = lineCeil and math.max(lineCeil, f) or f
    end
  end
  local cands = M.candidates(keys, lineFloor, lineCeil)
  if #cands == 0 then
    return nil, { key = 'edges.err.noSurfaces' }
  end
  local broad = {}
  for _, c in ipairs(cands) do
    for k in pairs(c.set) do
      broad[k] = true
    end
  end
  -- Sondage de tous les points ; le choix de l'ensemble se fait sur un point sur SAMPLE_EVERY.
  local n = origin.n
  local e = origin.doc.extra
  local rays = {}
  for i = 0, n - 1 do
    local x, y, z = origin:pos(i)
    local nx, nz = origin:leftNormal(i)
    rays[i] = { l = probe(index, broad, x, y, z, nx, nz), r = probe(index, broad, x, y, z, -nx, -nz) }
    if i % M.YIELD_EVERY == 0 then
      report(0.1 + 0.8 * i / n, 'edges.job.probe')
      platform.yield()
    end
  end
  local best
  local stats = {}
  for ci, c in ipairs(cands) do
    local d = {}
    local own, cover, total = 0, 0, 0
    for i = 0, n - 1, M.SAMPLE_EVERY do
      local fl, fr = e[i].v[F.sideLeft], e[i].v[F.sideRight]
      -- Bords du fichier non finis (NaN, infini) : point écarté, il ne peut rien départager.
      local finite = fl == fl and fr == fr and fl < math.huge and fr < math.huge
      if finite and (fl > 0 or fr > 0) and not (excluded and excluded(i)) then
        local r = rays[i]
        local el = edgeFor(r.l, c.set)
        local er = edgeFor(r.r, c.set)
        d[#d + 1] = el and math.abs(el - fl) or math.huge
        d[#d + 1] = er and math.abs(er - fr) or math.huge
      end
      -- Base « piste » : la ligne est-elle posée sur l'ensemble, et ses deux bords mesurables ?
      local r = rays[i]
      total = total + 1
      if r.l.n > 0 and c.set[r.l[1]] then
        own = own + 1
      end
      -- Bord mesuré, ou route qui continue au-delà de la portée sur les seules surfaces qui portent la ligne (nappes de
      -- route des tracés « freeroam » AE). Compter aussi les rayons traversant d'autres surfaces faisait choisir des
      -- ensembles trop larges (hors-piste goudronné de Mexico, trottoirs de Barcelona city ; étalonnage 18/12/2026).
      local function covered(ray)
        if edgeFor(ray, c.set) then
          return true
        end
        if ray.n == 0 or not ray.full then
          return false
        end
        for j = 1, ray.n do
          if not lineKeys[ray[j * 2 - 1]] then
            return false
          end
        end
        return true
      end
      if covered(r.l) and covered(r.r) then
        cover = cover + 1
      end
      if i % 2048 == 0 then
        platform.yield()
      end
    end
    local within = 0
    for _, v in ipairs(d) do
      if v <= M.AGREE_M then
        within = within + 1
      end
    end
    local med = median(d)
    local share = #d > 0 and within / #d or 0
    stats[ci] = {
      cand = c,
      median = med,
      share = share,
      own = total > 0 and own / total or 0,
      cover = total > 0 and cover / total or 0,
    }
    if med and (not best or med < best.median or (med == best.median and share > best.share)) then
      best = stats[ci]
    end
  end
  local basis = 'file'
  if not best or best.median > M.QUALITY_MEDIAN_MAX_M then
    -- Le fichier ne départage rien : base « piste », l'ensemble le plus strict qui porte la ligne.
    for ci = #cands, 1, -1 do
      local s = stats[ci]
      if s.own >= M.OWN_MIN_SHARE and s.cover >= M.COVER_MIN_SHARE then
        best, basis = s, 'track'
        break
      end
    end
  end
  if not best then
    return nil, { key = 'edges.err.noComparison' }
  end
  local left = ffi.new('double[?]', n)
  local right = ffi.new('double[?]', n)
  -- Bords du fichier plus étroits que la piste réelle (D17) : écart signé vrai bord − bord du fichier.
  local narrow, narrowCount, compared = {}, 0, 0
  for i = 0, n - 1 do
    local r = rays[i]
    left[i] = edgeFor(r.l, best.cand.set) or 0 / 0
    right[i] = edgeFor(r.r, best.cand.set) or 0 / 0
    if i % M.SAMPLE_EVERY == 0 and not (excluded and excluded(i)) then
      local fl, fr = e[i].v[F.sideLeft], e[i].v[F.sideRight]
      for _, pair in ipairs({ { left[i], fl }, { right[i], fr } }) do
        local real, file = pair[1], pair[2]
        if real == real and file == file and file < math.huge then
          local dd = real - file
          narrow[#narrow + 1] = dd
          compared = compared + 1
          if dd > M.AGREE_M then
            narrowCount = narrowCount + 1
          end
        end
      end
    end
    if i % 4096 == 0 then
      platform.yield()
    end
  end
  report(1, 'edges.job.done')
  local surfaces = {}
  for k in pairs(best.cand.set) do
    surfaces[#surfaces + 1] = k
  end
  table.sort(surfaces)
  return {
    index = index,
    keys = keys,
    set = best.cand.set,
    broad = broad,
    surfaces = surfaces,
    median = best.median,
    share = best.share,
    own = best.own,
    cover = best.cover,
    basis = basis,
    narrowMedian = median(narrow),
    narrowShare = compared > 0 and narrowCount / compared or 0,
    usable = basis == 'track' or (best.median ~= nil and best.median <= M.QUALITY_MEDIAN_MAX_M),
    skippedModels = skipped,
    origin = origin,
    left = left,
    right = right,
  }
end

---Mesure complète pour un tracé chargé : dossiers déduits du tracé, ligne d'origine, passages D15 écartés de la
---comparaison. Renvoie l'état rangé dans loaded.realEdges : { state = 'ready', result } ou { state = 'error', err }.
---@param layout {circuit:string, layout:string, dir:string}
---@param tracksDir string   -- <racine d'AC>/content/tracks
---@param fastDoc table      -- fast_lane d'origine
---@param job jobs.Job?
---@return table state
function M.forLayout(layout, tracksDir, fastDoc, job)
  local geometry = require('src/core/geometry')
  local d15 = require('src/core/diagnostics/d15')
  local circuitDir = paths.join(tracksDir, layout.circuit)
  if not circuitDir or not fastDoc then
    return { state = 'error', err = { key = 'fix.F15.unavailable' } }
  end
  local acRoot = paths.dirname(paths.dirname(paths.normalize(tracksDir)))
  local origin = geometry.line(fastDoc, true)
  local runs = d15.runs(origin)
  local skip = {}
  for _, r in ipairs(runs) do
    local i = r.i1
    while true do
      skip[i] = true
      if i == r.i2 then
        break
      end
      i = (i + 1) % origin.n
    end
  end
  local res, err = M.compute(
    {
      circuitDir = circuitDir,
      circuit = layout.circuit,
      layout = layout.layout,
      layoutDir = layout.dir,
      acRoot = acRoot,
    },
    origin,
    function(i)
      return skip[i] == true
    end,
    job
  )
  if not res then
    return { state = 'error', err = err }
  end
  return { state = 'ready', result = res }
end

M.POLY_STEP_M = 2.0 -- m, espacement minimal des points du tracé affiché

---Tracés des bords réels en coordonnées monde, d'après la ligne d'origine (calque de l'éditeur) : morceaux
---continus, coupés là où un point n'a pas de mesure ; un point gardé tous les POLY_STEP_M. Calculé une fois.
---@param re table
---@return {x:number, z:number}[][] pieces
function M.polylines(re)
  if re.pieces then
    return re.pieces
  end
  local o = re.origin
  local pieces = {}
  for _, side in ipairs({ 1, -1 }) do
    local cur, lx, lz
    for i = 0, o.n do
      local k = i % o.n
      local d = side == 1 and re.left[k] or re.right[k]
      if d == d and (i < o.n or o.closed) then
        local x, _, z = o:pos(k)
        local nx, nz = o:leftNormal(k)
        local px, pz = x + side * nx * d, z + side * nz * d
        if not cur then
          cur = {}
          pieces[#pieces + 1] = cur
          lx = nil
        end
        if not lx or (px - lx) ^ 2 + (pz - lz) ^ 2 >= M.POLY_STEP_M ^ 2 or i == o.n then
          cur[#cur + 1] = { x = px, z = pz }
          lx, lz = px, pz
        end
      else
        cur = nil
      end
    end
  end
  re.pieces = pieces
  return pieces
end

return M
