-- Boxes supplémentaires (PDR §14.3, v1.2, décision de l'utilisateur du 18/12/2026) : quand le modèle compte
-- moins de boxes (nœuds AC_PIT_n) que de places de grille (AC_START_n), de nouveaux boxes sont placés dans le
-- prolongement de la rangée existante, seulement là où la place est mesurée sur le modèle physique. Seulement
-- dans une copie « Nouveau circuit » : le fichier .kn5 d'origine n'est jamais modifié.
--
-- 1. Lecture des nœuds factices (classe 1) du .kn5 qui porte les AC_PIT_n : racine unique, dont l'arbre doit
--    finir exactement à la fin du fichier (sinon refus : on ne sait pas où ajouter).
-- 2. Rangée : axe des boxes existants (premier et dernier dans l'ordre de la rangée), pas médian entre voisins.
-- 3. Emplacements candidats de part et d'autre de la rangée, au même pas. Retenu si :
--    * sol : les FOOT_SAMPLES points de l'empreinte (±FOOT_ALONG_M en long, ±FOOT_ACROSS_M en large) sont sur
--      une surface trouvée sous les boxes existants ;
--    * murs : aucun triangle de mur physique (maillage <chiffres>WALL) dans le volume ±FOOT_ALONG_M en long,
--      ±WALL_MIN_M sur le côté, de WALL_FROM_M à WALL_ABOVE_M au-dessus du sol mesuré (test du triangle entier :
--      les murs de Donington font 20 m de haut et n'ont de sommets qu'au pied et au sommet).
-- 4. Écriture : le fichier d'origine, octet pour octet, avec le nombre d'enfants de la racine augmenté et les
--    nouveaux nœuds AC_PIT_n ajoutés à la fin (même orientation et même octet « actif » que le dernier box ;
--    hauteur = sol mesuré + hauteur médiane des boxes existants au-dessus de leur sol). Relu et vérifié.
local ffi = require('ffi')
local ini = require('src/core/ini_io')
local json = require('src/core/json')
local atomic = require('src/core/atomic')
local te = require('src/core/track_edges')
local kn5 = require('src/core/kn5_io')
local platform = require('src/core/platform')
local paths = require('src/core/paths')

local M = {}

M.FOOT_ALONG_M = 3.0 -- m, demi-longueur de l'empreinte d'un box
M.FOOT_ACROSS_M = 2.0 -- m, demi-largeur de l'empreinte d'un box
M.WALL_MIN_M = 2.5 -- m, distance latérale minimale à un mur (demi-largeur d'une voiture + 1,5 m)
M.WALL_FROM_M = 0.1 -- m, hauteur au-dessus du sol à partir de laquelle un mur gêne (un mur plus bas ne dépasse pas)
M.WALL_ABOVE_M = 3.0 -- m, murs pris en compte au-dessus du sol du box
M.SEARCH_SLOTS = 12 -- emplacements examinés de chaque côté de la rangée
M.MAX_NODES = 100000 -- nœuds lus au plus
M.SUFFIX = '_whkpits' -- ajouté au nom du .kn5 réécrit (le fichier copié reste tel quel)
M.MAX_KN5_BYTES = 64 * 1024 * 1024 -- octets : au-delà, le .kn5 des boxes n'est pas réécrit
M.MAX_DEPTH = 64

local IDENTITY = { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 }

-- Produit de matrices 4×4 en ligne (v' = v·A·B).
local function mul(a, b)
  local o = {}
  for i = 0, 3 do
    for j = 0, 3 do
      local s = 0
      for k = 0, 3 do
        s = s + a[i * 4 + k + 1] * b[k * 4 + j + 1]
      end
      o[i * 4 + j + 1] = s
    end
  end
  return o
end

-- Inverse d'une matrice affine 4×4 en ligne (dernière colonne 0,0,0,1) ; nil si non inversible.
local function inverse(m)
  local a, b, c = m[1], m[2], m[3]
  local d, e, f = m[5], m[6], m[7]
  local g, h, i = m[9], m[10], m[11]
  local det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
  if math.abs(det) < 1e-12 then
    return nil
  end
  local r = {
    (e * i - f * h) / det,
    (c * h - b * i) / det,
    (b * f - c * e) / det,
    0,
    (f * g - d * i) / det,
    (a * i - c * g) / det,
    (c * d - a * f) / det,
    0,
    (d * h - e * g) / det,
    (b * g - a * h) / det,
    (a * e - b * d) / det,
    0,
  }
  local tx, ty, tz = m[13], m[14], m[15]
  r[13] = -(tx * r[1] + ty * r[5] + tz * r[9])
  r[14] = -(tx * r[2] + ty * r[6] + tz * r[10])
  r[15] = -(tx * r[3] + ty * r[7] + tz * r[11])
  r[16] = 1
  return r
end

---@class pit_boxes.Node
---@field cls integer
---@field name string
---@field depth integer
---@field nchOffset integer    -- position (0-based) de l'entier « nombre d'enfants »
---@field active integer
---@field world number[]?      -- matrice monde (nœuds factices)

---Lit l'arbre de nœuds d'un .kn5 en mémoire (textures et matériaux sautés, maillages sautés).
---@param data string
---@return {nodes:pit_boxes.Node[], root:pit_boxes.Node, rootLocal:number[]}? tree
---@return string? err
function M.readTree(data)
  local p = 0
  local size = #data
  local function need(n)
    if n < 0 or p + n > size then
      error('kn5 : fin de fichier inattendue', 0)
    end
  end
  -- Lecture par octets et copies dans des tampons FFI : aucun pointeur vers la chaîne Lua (un pointeur sur une
  -- chaîne fait planter LuaJIT compilé, comme pour spline_io.read).
  local function i32()
    need(4)
    local b1, b2, b3, b4 = data:byte(p + 1, p + 4)
    p = p + 4
    local v = b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
    if v >= 2147483648 then
      v = v - 4294967296
    end
    return v
  end
  local fbuf = ffi.new('float[16]')
  local function count(what)
    local v = i32()
    if v < 0 or v > 5e7 then
      error('kn5 : nombre invalide (' .. what .. ')', 0)
    end
    return v
  end
  local function str()
    local n = count('chaîne')
    need(n)
    local s = data:sub(p + 1, p + n)
    p = p + n
    return s
  end
  local function skip(n)
    need(n)
    p = p + n
  end
  local function f32s(n)
    need(4 * n)
    ffi.copy(fbuf, data:sub(p + 1, p + 4 * n), 4 * n)
    local o = {}
    for k = 0, n - 1 do
      o[k + 1] = fbuf[k]
    end
    p = p + 4 * n
    return o
  end
  local ok, res = pcall(function()
    need(6)
    if data:sub(1, 6) ~= 'sc6969' then
      error('kn5 : signature absente', 0)
    end
    p = 6
    local version = i32()
    if version > 5 then
      i32()
    end
    for _ = 1, count('textures') do
      i32()
      str()
      skip(count('taille de texture'))
    end
    for _ = 1, count('matériaux') do
      str()
      str()
      skip(2)
      i32()
      for _ = 1, count('propriétés') do
        str()
        skip(4 + 36)
      end
      for _ = 1, count('échantillonneurs') do
        str()
        i32()
        str()
      end
    end
    local nodes = {}
    local rootLocal
    local function node(parent, depth)
      if depth > M.MAX_DEPTH or #nodes >= M.MAX_NODES then
        error('kn5 : arbre trop grand', 0)
      end
      local cls = i32()
      local name = str()
      local nchOffset = p
      local nch = count('enfants')
      need(1)
      local active = data:byte(p + 1)
      p = p + 1
      local nd = { cls = cls, name = name, depth = depth, nchOffset = nchOffset, active = active }
      nodes[#nodes + 1] = nd
      local world = parent
      if cls == 1 then
        local loc = f32s(16)
        if depth == 0 then
          rootLocal = loc
        end
        world = mul(loc, parent)
        nd.world = world
      elseif cls == 2 then
        skip(3)
        skip(count('sommets') * kn5.VERTEX_BYTES)
        skip(count('indices') * 2)
        skip(4 + 4 + 8 + 16 + 1)
      else
        error('kn5 : nœud de classe ' .. cls .. ' (non pris en charge)', 0)
      end
      for _ = 1, nch do
        node(world, depth + 1)
      end
    end
    node(IDENTITY, 0)
    if p ~= size then
      error('kn5 : données après l’arbre de nœuds', 0)
    end
    if nodes[1].cls ~= 1 then
      error('kn5 : racine qui n’est pas un nœud factice', 0)
    end
    return { nodes = nodes, root = nodes[1], rootLocal = rootLocal }
  end)
  if not ok then
    return nil, tostring(res)
  end
  return res
end

-- Nœuds AC_<prefix>_<n> d'un arbre : liste triée par n.
local function numbered(tree, prefix)
  local out = {}
  for _, nd in ipairs(tree.nodes) do
    local k = nd.cls == 1 and nd.name:match('^AC_' .. prefix .. '_(%d+)$')
    if k then
      out[#out + 1] = { n = tonumber(k), node = nd }
    end
  end
  table.sort(out, function(a, b)
    return a.n < b.n
  end)
  return out
end

M.numbered = numbered

-- Octets d'un entier 32 bits signé et d'un flottant 32 bits (petit-boutiste).
local function i32bytes(v)
  local b = ffi.new('int32_t[1]', v)
  return ffi.string(b, 4)
end
local function f32bytes(list)
  local b = ffi.new('float[?]', #list)
  for k, v in ipairs(list) do
    b[k - 1] = v
  end
  return ffi.string(b, 4 * #list)
end

---Fichier .kn5 avec des nœuds factices ajoutés comme enfants de la racine : les octets d'origine sont gardés,
---seul le nombre d'enfants de la racine change, les nœuds sont ajoutés à la fin.
---@param data string
---@param tree table   -- M.readTree(data)
---@param add {name:string, world:number[], active:integer}[]
---@return string? data
---@return string? err
function M.append(data, tree, add)
  local inv = inverse(tree.rootLocal)
  if not inv then
    return nil, 'matrice de la racine non inversible'
  end
  local parts = {}
  for _, a in ipairs(add) do
    -- Matrice locale sous la racine : monde = locale · racine, donc locale = monde · racine⁻¹.
    local loc = mul(a.world, inv)
    parts[#parts + 1] = i32bytes(1)
      .. i32bytes(#a.name)
      .. a.name
      .. i32bytes(0)
      .. string.char(a.active)
      .. f32bytes(loc)
  end
  local off = tree.root.nchOffset
  local b1, b2, b3, b4 = data:byte(off + 1, off + 4)
  local nch = b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
  return data:sub(1, off) .. i32bytes(nch + #add) .. data:sub(off + 5) .. table.concat(parts)
end

-- Triangles des murs physiques, à plat : { ax, ay, az, bx, by, bz, cx, cy, cz, ymin, ymax }.
local function wallTris(walls)
  local tris = {}
  for _, m in ipairs(walls) do
    local v, ix = m.v, m.idx
    for q = 0, m.nIdx - 3, 3 do
      local a, b, c = v[ix[q]], v[ix[q + 1]], v[ix[q + 2]]
      tris[#tris + 1] = {
        a.x,
        a.y,
        a.z,
        b.x,
        b.y,
        b.z,
        c.x,
        c.y,
        c.z,
        math.min(a.y, b.y, c.y),
        math.max(a.y, b.y, c.y),
      }
      if q % 3000 == 0 then
        platform.yield()
      end
    end
  end
  return tris
end

-- Le triangle (projeté en plan, coordonnées locales u, v) touche-t-il le rectangle |u| ≤ hu, |v| ≤ hv ?
-- Séparation sur les axes u, v et les normales des trois côtés (un triangle vertical, aplati en segment, est
-- traité de la même façon).
local function triHitsRect(u, v, hu, hv)
  if math.max(u[1], u[2], u[3]) < -hu or math.min(u[1], u[2], u[3]) > hu then
    return false
  end
  if math.max(v[1], v[2], v[3]) < -hv or math.min(v[1], v[2], v[3]) > hv then
    return false
  end
  for k = 1, 3 do
    local j = k % 3 + 1
    local nx, ny = v[j] - v[k], u[k] - u[j]
    if nx ~= 0 or ny ~= 0 then
      local tmin, tmax = math.huge, -math.huge
      for q = 1, 3 do
        local d = u[q] * nx + v[q] * ny
        tmin, tmax = math.min(tmin, d), math.max(tmax, d)
      end
      local r = hu * math.abs(nx) + hv * math.abs(ny)
      if tmax < -r or tmin > r then
        return false
      end
    end
  end
  return true
end

M.triHitsRect = triHitsRect

---Emplacements de boxes supplémentaires, mesurés sur le modèle physique.
---@param boxes {x:number, y:number, z:number}[]   -- boxes existants, dans l'ordre AC_PIT_0, 1, …
---@param need integer
---@param index table      -- track_edges.buildIndex des surfaces praticables
---@param walls table[]    -- maillages des murs (kn5.Mesh)
---@param opts {existing:boolean?}?  -- existing : contrôle des boxes existants eux-mêmes (contre-épreuve)
---@return {x:number, y:number, z:number, k:integer}[] chosen
---@return table info
function M.findSlots(boxes, need, index, walls, opts)
  local nb = #boxes
  local info = { boxes = nb, need = need }
  if nb < 2 or need <= 0 then
    return {}, info
  end
  -- Axe de la rangée : du box le plus éloigné du premier vers… (ordre le long de l'axe principal).
  local a, far, fd = boxes[1], boxes[1], -1
  for _, b in ipairs(boxes) do
    local d = (b.x - a.x) ^ 2 + (b.z - a.z) ^ 2
    if d > fd then
      far, fd = b, d
    end
  end
  local ux, uz = far.x - a.x, far.z - a.z
  local ul = math.sqrt(ux * ux + uz * uz)
  if ul < 1e-6 then
    return {}, info
  end
  ux, uz = ux / ul, uz / ul
  local vx, vz = -uz, ux
  local along = {}
  for _, b in ipairs(boxes) do
    along[#along + 1] = { t = (b.x - a.x) * ux + (b.z - a.z) * uz, b = b }
  end
  table.sort(along, function(p, q)
    return p.t < q.t
  end)
  local gaps = {}
  for k = 2, #along do
    gaps[#gaps + 1] = along[k].t - along[k - 1].t
  end
  table.sort(gaps)
  local step = gaps[math.floor(#gaps / 2) + 1]
  info.step = step
  if not step or step < 2 * M.FOOT_ALONG_M then
    return {}, info
  end
  -- Surfaces et hauteur au-dessus du sol des boxes existants.
  local keys, lifts = {}, {}
  local function footprint(x, y, z)
    local list = {}
    for _, du in ipairs({ -M.FOOT_ALONG_M, 0, M.FOOT_ALONG_M }) do
      for _, dv in ipairs({ -M.FOOT_ACROSS_M, 0, M.FOOT_ACROSS_M }) do
        local key, h = te.surfaceAt(index, x + ux * du + vx * dv, y, z + uz * du + vz * dv)
        list[#list + 1] = { key = key, h = h }
      end
    end
    return list
  end
  for _, b in ipairs(boxes) do
    for q, s in ipairs(footprint(b.x, b.y, b.z)) do
      if s.key then
        keys[s.key] = true
      end
      if q == 5 and s.h then
        lifts[#lifts + 1] = b.y - s.h
      end
    end
  end
  table.sort(lifts)
  local lift = lifts[math.floor(#lifts / 2) + 1]
  if not lift then
    return {}, info
  end
  info.lift = lift
  local tris = wallTris(walls)
  -- Un mur gêne si un de ses triangles occupe la bande de hauteur [sol + WALL_FROM_M, sol + WALL_ABOVE_M] et
  -- touche, en plan, l'empreinte élargie à ±WALL_MIN_M sur le côté (contrôle par triangle entier : un mur haut
  -- n'a de sommets qu'au pied et au sommet).
  local function wallFree(x, y, z)
    local reach = M.FOOT_ALONG_M + M.WALL_MIN_M + 1
    for q, tr in ipairs(tris) do
      if tr[11] > y + M.WALL_FROM_M and tr[10] < y + M.WALL_ABOVE_M then
        local us, vs, near = {}, {}, false
        for k = 0, 2 do
          local dx, dz = tr[k * 3 + 1] - x, tr[k * 3 + 3] - z
          us[k + 1] = dx * ux + dz * uz
          vs[k + 1] = dx * vx + dz * vz
          if math.abs(us[k + 1]) < reach or math.abs(vs[k + 1]) < reach then
            near = true
          end
        end
        if near and triHitsRect(us, vs, M.FOOT_ALONG_M, M.WALL_MIN_M) then
          return false
        end
      end
      if q % 20000 == 0 then
        platform.yield()
      end
    end
    return true
  end
  -- Prolongement de la rangée : position et hauteur interpolées entre les deux boxes d'extrémité.
  local first, last = along[1], along[#along]
  local span = last.t - first.t
  local function slot(k)
    -- k < 0 : avant le premier box ; k > 0 : après le dernier.
    local t = k < 0 and (first.t + k * step) or (last.t + k * step)
    local f = span > 0 and (t - first.t) / span or 0
    local bx = first.b.x + (last.b.x - first.b.x) * f
    local bz = first.b.z + (last.b.z - first.b.z) * f
    local by = first.b.y + (last.b.y - first.b.y) * f
    return bx, by, bz
  end
  local chosen = {}
  if opts and opts.existing then
    for _, b in ipairs(boxes) do
      local ok, floor = true, nil
      for q, s in ipairs(footprint(b.x, b.y - lift, b.z)) do
        if not s.key or not keys[s.key] then
          ok = false
        end
        if q == 5 then
          floor = s.h
        end
      end
      if ok and floor and wallFree(b.x, floor, b.z) then
        chosen[#chosen + 1] = { x = b.x, y = b.y, z = b.z, k = 0 }
      end
    end
    return chosen, info
  end
  for d = 1, M.SEARCH_SLOTS do
    for _, k in ipairs({ -d, d }) do
      if #chosen < need then
        local x, y, z = slot(k)
        local ok, floor = true, nil
        for q, s in ipairs(footprint(x, y - lift, z)) do
          if not s.key or not keys[s.key] then
            ok = false
            break
          end
          if q == 5 then
            floor = s.h
          end
        end
        if ok and floor and wallFree(x, floor, z) then
          chosen[#chosen + 1] = { x = x, y = floor + lift, z = z, k = k }
        end
      end
    end
  end
  return chosen, info
end

-- Remplace la valeur d'un champ JSON texte ou nombre ("pitboxes": "30" ou 30) sans toucher au reste.
local function setJsonNumber(text,field,n,add)
  if type(n)~='number' or n<0 or n%1~=0 then return nil end
  local doc,r=json.trackField(text,field)
  if not doc then return nil end
  local v=tostring(n)
  if r.first then
    if type(doc[field])=='string' then v='"'..v..'"' end
    return text:sub(1,r.first-1)..v..text:sub(r.last+1)
  end
  if add then
    return text:sub(1,r.root)..'"'..field..'":'..v..(next(doc) and ',' or '')..text:sub(r.root+1)
  end
end

M.setJsonNumber = setJsonNumber
function M.withCount(text,n)
  if not text or not n then return text end
  return setJsonNumber(text,'pitboxes',n,true)
end

---@class pit_boxes.CopyOpts
---@field copyDir string
---@field circuit string
---@field layout string
---@field layoutDir string
---@field acRoot string?
---@field uiFile string?
---@field allowed fun(p:string):boolean

---Ajoute des boxes dans un tracé d'une copie « Nouveau circuit » (fichiers créés par l'app seulement) :
---nouveau .kn5 <nom>_whkpits.kn5 à côté de l'ancien, models_<tracé>.ini de la copie pointé dessus, champ
---« pitboxes » de ui_track.json mis au nombre réel. allowed(path) contrôle chaque écriture.
---@param o pit_boxes.CopyOpts
---@return {before:integer, after:integer, starts:integer, added:integer, file:string?}? result
---@return table? err   -- { key, params }
function M.addToCopy(o)
  local iniPath
  for _, name in ipairs(o.layout ~= '' and { 'models_' .. o.layout .. '.ini', 'models.ini' } or { 'models.ini' }) do
    local pth = paths.join(o.copyDir, name)
    if pth and platform.exists(pth) then
      iniPath = pth
      break
    end
  end
  if not iniPath then
    return nil, { key = 'pits.err.noModels' }
  end
  local function incomplete() return nil,{key='pits.err.incomplete'} end
  local iniText=platform.readFile(iniPath)
  if not iniText then return incomplete() end
  local keys=te.layoutKeys(o.acRoot,o.copyDir,o.layoutDir)
  local match=te.keyMatcher(keys)
  local function want(name)
    return match(name)~=nil or name:upper():match('^%d+WALL')~=nil
  end
  local files,skipped,sections=te.modelFiles(o.copyDir,o.circuit,o.layout,want)
  if #skipped>0 or #files==0 then return incomplete() end
  local pitFile, pitData, pitTree, boxes, starts = nil, nil, nil, {}, 0
  local meshes,walls,ids,section={},{},{}
  for i,f in ipairs(files) do
    local r=kn5.load(f,want)
    if not r or r.partial then return incomplete() end
    for _,m in ipairs(r.meshes) do
      if m.name:upper():match('^%d+WALL') or match(m.name)=='WALL' then
        walls[#walls+1]=m
      else
        meshes[#meshes+1]={name=m.name,key=match(m.name),mesh=m}
      end
    end
    local hasPits=false
    for name in pairs(r.anchors) do
      local k=tonumber(name:match('^AC_START_(%d+)$'))
      if k then
        if ids[k] or k>=256 then return incomplete() end
        ids[k],starts=true,starts+1
      elseif name:match('^AC_PIT_%d+$') then
        hasPits=true
      end
    end
    if hasPits then
      if pitFile then return nil,{key='pits.err.split'} end
      local size=platform.fileSize(f)
      if not size or size<=0 or size>M.MAX_KN5_BYTES then return incomplete() end
      pitData=platform.readFile(f)
      pitTree=pitData and #pitData==size and M.readTree(pitData)
      if not pitTree then return incomplete() end
      pitFile,section=f,sections[i]
      for j,e in ipairs(numbered(pitTree,'PIT')) do
        if e.n~=j-1 then return incomplete() end
        local w=e.node.world
        boxes[j]={x=w[13],y=w[14],z=w[15],node=e.node}
      end
      if #boxes==0 then return incomplete() end
    end
    platform.yield()
  end
  for i=0,starts-1 do if not ids[i] then return incomplete() end end
  if not pitFile then
    return nil, { key = 'pits.err.noPits' }
  end
  local res = { before = #boxes, after = #boxes, starts = starts, added = 0 }
  if paths.basename(pitFile):lower():find(M.SUFFIX, 1, true) then
    return res -- boxes déjà ajoutés par l'app dans cette copie
  end
  local need = starts - #boxes
  if need <= 0 then
    return res
  end
  -- Modèle physique de la copie : surfaces praticables et murs.
  if #meshes == 0 then
    return nil, { key = 'edges.err.noPhysics' }
  end
  local index=te.buildIndex(meshes)
  if not index or index.n==0 or index.excluded>0 then return incomplete() end
  local slots=M.findSlots(boxes,need,index,walls)
  if #slots == 0 then
    return res
  end
  -- Nouveaux nœuds : orientation et octet « actif » du dernier box, numéros à la suite.
  local last = boxes[#boxes].node
  local add = {}
  for q, s in ipairs(slots) do
    local w = {}
    for k = 1, 16 do
      w[k] = last.world[k]
    end
    w[13], w[14], w[15] = s.x, s.y, s.z
    add[#add + 1] = { name = 'AC_PIT_' .. (#boxes + q - 1), world = w, active = last.active }
  end
  local newData, ae = M.append(pitData, pitTree, add)
  if not newData then
    return nil, { key = 'pits.err.write', params = { message = tostring(ae) } }
  end
  -- Contrôle : relu, mêmes nœuds plus les nouveaux, octets d'origine gardés (hors nombre d'enfants de la racine).
  local check = M.readTree(newData)
  local off = pitTree.root.nchOffset
  if
    not check
    or #check.nodes ~= #pitTree.nodes + #add
    or newData:sub(1, off) ~= pitData:sub(1, off)
    or newData:sub(off + 5, #pitData) ~= pitData:sub(off + 5)
    or #numbered(check, 'PIT') ~= #boxes + #add
  then
    return nil, { key = 'pits.err.write', params = { message = 'relecture différente' } }
  end
  local base = paths.basename(pitFile)
  local newName = base:gsub('%.[kK][nN]5$', '') .. M.SUFFIX .. '.kn5'
  local newPath = paths.join(o.copyDir, newName)
  -- Le même fichier peut aussi être cité par une section DYNAMIC_OBJECT_n.
  local doc=ini.parse(iniText)
  if not section or not ini.findSection(doc,section) then return nil,{key='pits.err.models'} end
  ini.set(doc,section,'FILE',newName)
  local replaced=ini.serialize(doc)
  if not newPath or platform.exists(newPath) or not o.allowed(newPath) or not o.allowed(iniPath)
    or (o.uiFile and not o.allowed(o.uiFile)) then
    return nil, { key = 'save.copy.err.outside', params = { path = tostring(newPath) } }
  end
  local after=#boxes+#add
  local ui=o.uiFile and platform.readFile(o.uiFile)
  local nui=ui and M.withCount(ui,after)
  if (o.uiFile and not nui) or platform.readFile(iniPath)~=iniText or platform.readFile(pitFile)~=pitData then
    return incomplete()
  end
  -- Le nouveau KN5 reste inactif jusqu'à la publication du fichier models*.ini.
  local ok,we=atomic.write(o.copyDir,newPath,newData)
  if ok then
    local change=ui~=nui
    if change then ok,we=atomic.write(o.copyDir,o.uiFile,nui) end
    if ok then
      ok,we=atomic.write(o.copyDir,iniPath,replaced)
      if not ok and change and platform.readFile(o.uiFile)==nui then
        local restored,msg=atomic.write(o.copyDir,o.uiFile,ui)
        if not restored then we=tostring(we)..' / '..tostring(msg) end
      end
    end
    if not ok and platform.readFile(iniPath)==iniText and platform.readFile(newPath)==newData then
      platform.deleteFile(newPath)
    end
  end
  if not ok then return nil,{key='pits.err.write',params={message=tostring(we)}} end
  res.after,res.added,res.file=after,#add,newName
  return res
end

return M
