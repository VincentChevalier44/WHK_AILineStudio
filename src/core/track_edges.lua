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

---Lit les clés de surfaces (KEY, friction, validité, stands) d'un ou plusieurs surfaces.ini ; les suivants
---remplacent les précédents, clé par clé. DAMPING sert seulement au fond de carte (track_surfaces).
---@param texts string[]
---@return table<string, {friction:number, valid:boolean, pitlane:boolean, damping:number}>
function M.surfaceKeys(texts)
  local keys = {}
  for _, text in ipairs(texts) do
    local doc = ini.parse(text)
    for _, sec in ipairs(ini.sections(doc)) do
      local k = ini.get(doc, sec.name, 'KEY')
      if k and k ~= '' then
        local valid=tonumber(ini.get(doc,sec.name,'IS_VALID_TRACK') or '')
        keys[k:upper()] = {
          friction = tonumber(ini.get(doc, sec.name, 'FRICTION') or '') or 0,
          valid = (valid or 0) ~= 0,
          pitlane = tonumber(ini.get(doc, sec.name, 'IS_PITLANE') or '') == 1,
          declared = valid==1 or valid==0,
          damping = tonumber(ini.get(doc, sec.name, 'DAMPING') or '') or 0,
        }
      end
    end
  end
  return keys
end

function M.layoutKeys(acRoot,circuitDir,layoutDir)
  local texts = {}
  if acRoot then
    local sys = paths.join(acRoot, 'system', 'data', 'surfaces.ini')
    texts[#texts + 1] = sys and platform.readFile(sys) or nil
  end
  local trackSurf = paths.join(layoutDir, 'data', 'surfaces.ini')
  if not paths.same(layoutDir,circuitDir) then
    local common=paths.join(circuitDir,'data','surfaces.ini')
    if common then texts[#texts+1]=platform.readFile(common) or nil end
  end
  local tt = trackSurf and platform.readFile(trackSurf)
  if tt then
    texts[#texts + 1] = tt
  end
  return M.surfaceKeys(texts)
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
    local rest = name:upper():match('^%s*%d+[_%s%-]*(.*)$')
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

-- Les sections DYNAMIC_OBJECT_n décrivent des objets mobiles, pas le sol du circuit.
local function modelPath(dir,name)
  if not name:lower():match('%.kn5$') or name:find('^[/\\]') then return nil end
  local path=dir
  for part in name:gmatch('[^/\\]+') do
    if not paths.checkSegment(part) then return nil end
    path=paths.join(path,part)
    if not path then return nil end
  end
  return paths.checkInside(dir,path) and path or nil
end

-- Ne pas transformer un modèle sans connaître sa convention de rotation. Un décor décalé ne
-- rend pas la mesure partielle si le KN5 entier a pu être écarté, sans charger ses sommets.
local function scenery(path,want)
  local relevant=false
  local info=kn5.load(path,function(name)
    if want(name) then relevant=true end
    return false
  end)
  platform.yield()
  return info and not info.partial and not relevant and not next(info.anchors)
    and not next(info.marks) and #info.doors==0 or false
end

---Modèles statiques .kn5 du tracé, chemins absolus, et fichiers non vérifiés.
---@param circuitDir string
---@param circuit string
---@param layout string   -- '' : tracé à la racine
---@param want function? -- maillages à préserver en plus des points de repère
---@return string[] files, string[] skipped, string[] sections
function M.modelFiles(circuitDir, circuit, layout, want)
  local candidates = {}
  if layout ~= '' then
    candidates[#candidates + 1] = paths.join(circuitDir, 'models_' .. layout .. '.ini')
  end
  candidates[#candidates + 1] = paths.join(circuitDir, 'models.ini')
  for _, p in ipairs(candidates) do
    local text = p and platform.readFile(p)
    if text then
      local doc = ini.parse(text)
      local files, skipped, seen, decorations, names = {}, {}, {}, {}, {}
      local sections=ini.sections(doc)
      for _,sec in ipairs(sections) do
        local id=sec.name:upper():match('^MODEL_(%d+)$')
        if id then seen[id]=(seen[id] or 0)+1 end
      end
      for _, sec in ipairs(sections) do
        local id=sec.name:upper():match('^MODEL_(%d+)$')
        if id then
          local function value(key)
            local i=ini.findKeyLine(doc,sec,key)
            return i and ini.lineValue(doc.lines[i])
          end
          local f=(value('FILE') or ''):gsub('^%s*"',''):gsub('"%s*$',''):gsub('^%.[/\\]','')
          local fp=modelPath(circuitDir,f)
          if not fp or seen[id]>1 then
            skipped[#skipped+1]=f=='' and sec.name or f
          elseif zero(value('POSITION')) and zero(value('ROTATION')) then
            files[#files+1]=fp
            names[#files]=sec.name
          else
            local key=fp:lower()
            if want and decorations[key]==nil then decorations[key]=scenery(fp,want) end
            if not decorations[key] then skipped[#skipped+1]=f end
          end
        end
      end
      return files, skipped, names
    end
  end
  local main = paths.join(circuitDir, circuit .. '.kn5')
  return main and { main } or {}, {}, {}
end

-- Index spatial des triangles : positions dans un tableau float, cases de CELL_M (clé numérique).
local function cellKey(gx, gz)
  return (gx + 1048576) * 2097152 + (gz + 1048576)
end

-- Les clés d'un niveau occupent 2^42 valeurs. Chaque triangle appartient à un
-- seul niveau. Une case mesure 4 m puis 32 m, 256 m… pour les grandes faces.
local LEVEL_STRIDE=4398046511104
local LEVEL_SCALE=8
local INDEX_LIMIT={key='edges.err.indexLimit'}
local OVERLAP={key='edges.err.overlap'}
M.MAX_REFERENCES=32000000

-- Plage horizontale d'un côté du triangle à l'intérieur d'une bande de la grille.
local function clipSide(lo,hi,ax,az,bx,bz,bottom,top)
  if bz<az then ax,az,bx,bz=bx,bz,ax,az end
  if az>top or bz<bottom then return lo,hi end
  local left,right=ax,bx
  if az<bottom then left=ax+(bx-ax)*((bottom-az)/(bz-az)) end
  if bz>top then right=ax+(bx-ax)*((top-az)/(bz-az)) end
  return math.min(lo,left,right), math.max(hi,left,right)
end

-- Les longues diagonales couvrent parfois plus de dix mille cases dans leur
-- rectangle mais seulement quelques centaines au sol. Découper par rangée
-- avant d'allouer les listes. surfaceAt tranche ensuite par barycentres.
local function eachCell(P, t, fn)
  local C = M.CELL_M
  local o = t * 9
  local ax,az,bx,bz,cx,cz=P[o]/C,P[o+2]/C,P[o+3]/C,P[o+5]/C,P[o+6]/C,P[o+8]/C
  local x0,x1=math.floor(math.min(ax,bx,cx)),math.floor(math.max(ax,bx,cx))
  local z0,z1=math.floor(math.min(az,bz,cz)),math.floor(math.max(az,bz,cz))
  local cells=(x1-x0+1)*(z1-z0+1)
  local level=0
  if cells>64 then
    if math.max(x1-x0,z1-z0)>65536 then error(INDEX_LIMIT,0) end
    while cells>64 do
      ax,az,bx,bz,cx,cz=ax/LEVEL_SCALE,az/LEVEL_SCALE,bx/LEVEL_SCALE,bz/LEVEL_SCALE,cx/LEVEL_SCALE,cz/LEVEL_SCALE
      x0,x1=math.floor(x0/LEVEL_SCALE),math.floor(x1/LEVEL_SCALE)
      z0,z1=math.floor(z0/LEVEL_SCALE),math.floor(z1/LEVEL_SCALE)
      cells=(x1-x0+1)*(z1-z0+1)
      level=level+1
    end
  end
  local base=level*LEVEL_STRIDE
  if cells<=16 or x0==x1 or z0==z1 then
    for gz=z0,z1 do
      for gx=x0,x1 do fn(base+cellKey(gx,gz),t) end
    end
    return level
  end
  -- Inclure les deux côtés d'une arête sur la grille et la tolérance de surfaceAt.
  local dx,dz=(x1-x0+1)*0.000003,(z1-z0+1)*0.000003
  for gz=z0,z1 do
    local bottom,top=gz-dz,gz+1+dz
    local lo,hi=clipSide(math.huge,-math.huge,ax,az,bx,bz,bottom,top)
    lo,hi=clipSide(lo,hi,bx,bz,cx,cz,bottom,top)
    lo,hi=clipSide(lo,hi,cx,cz,ax,az,bottom,top)
    for gx=math.max(x0,math.floor(lo-dx)),math.min(x1,math.floor(hi+dx)) do
      fn(base+cellKey(gx,gz),t)
    end
  end
  return level
end

local function validPoint(p)
  return math.abs(p.x)<4000000 and math.abs(p.y)<4000000 and math.abs(p.z)<4000000
end

-- Contrôle de cohérence avant allocation. L'aire projetée totale divisée par
-- celle du rectangle englobant donne le nombre moyen de surfaces superposées.
-- 128 est un garde-fou interne très au-delà d'un échangeur, pas une règle d'AC.
local function overlapping(mesh)
  if mesh.nIdx<768 then return false end
  local I,v=mesh.idx,mesh.v
  local x,z,X,Z,area=math.huge,math.huge,-math.huge,-math.huge,0
  for i=0,mesh.nIdx-3,3 do
    local a,b,c=v[I[i]],v[I[i+1]],v[I[i+2]]
    x,X=math.min(x,a.x,b.x,c.x),math.max(X,a.x,b.x,c.x)
    z,Z=math.min(z,a.z,b.z,c.z),math.max(Z,a.z,b.z,c.z)
    area=area+math.abs((b.x-a.x)*(c.z-a.z)-(c.x-a.x)*(b.z-a.z))
    if i%24576==24573 then platform.yield() end
  end
  return area>256*math.max(1,(X-x)*(Z-z))
end

local function buildIndex(meshes)
  local nt,excluded=0,0
  local usable={}
  for _,m in ipairs(meshes) do
    local n=math.floor(m.mesh.nIdx/3)
    if overlapping(m.mesh) then
      excluded=excluded+n
    else
      nt=nt+n
      usable[#usable+1]=m
    end
    if excluded>=1000000 then return nil,OVERLAP end
  end
  if excluded>0 and excluded>=nt then return nil,OVERLAP end
  if nt>M.MAX_REFERENCES then return nil,INDEX_LIMIT end
  local P = ffi.new('float[?]', math.max(1, nt * 9))
  local kid = ffi.new('uint16_t[?]', math.max(1, nt))
  local names, nameId = {}, {}
  local t = 0
  for _, m in ipairs(usable) do
    local id = nameId[m.key]
    if not id then
      names[#names + 1] = m.key
      id = #names
      nameId[m.key] = id
    end
    local v, idx = m.mesh.v, m.mesh.idx
    for q = 0, m.mesh.nIdx - 3, 3 do
      local a, b, c = v[idx[q]], v[idx[q + 1]], v[idx[q + 2]]
      if validPoint(a) and validPoint(b) and validPoint(c) then
        local o = t * 9
        P[o], P[o + 1], P[o + 2] = a.x, a.y, a.z
        P[o + 3], P[o + 4], P[o + 5] = b.x, b.y, b.z
        P[o + 6], P[o + 7], P[o + 8] = c.x, c.y, c.z
        kid[t] = id
        t = t + 1
      end
      if q % (3*M.TRI_BATCH) == 0 then
        platform.yield()
      end
    end
    platform.yield()
  end
  -- Deux passes : nombre de triangles par case, puis remplissage.
  local count,start = {},{}
  local total = 0
  local function add(ck)
    count[ck] = (count[ck] or 0) + 1
    total = total + 1
    if total>M.MAX_REFERENCES then error(INDEX_LIMIT,0) end
    if total%8192==0 then platform.yield() end
  end
  local levels=0
  for q = 0, t - 1 do levels=math.max(levels,eachCell(P,q,add)) end
  local off,num = 0,0
  for ck, c in pairs(count) do
    start[ck],count[ck] = off,0
    off,num = off+c,num+1
    if num%4096==0 then platform.yield() end
  end
  local list = ffi.new('int32_t[?]', math.max(1, total))
  local filled = 0
  local function insert(ck,q)
    local n=count[ck]
    list[start[ck]+n] = q
    count[ck] = n+1
    filled=filled+1
    if filled%8192==0 then platform.yield() end
  end
  for q = 0, t - 1 do eachCell(P,q,insert) end
  return { P=P, kid=kid, names=names, start=start, count=count, list=list, n=t, excluded=excluded+nt-t,
    references=total, levels=levels }
end

---Index compact des triangles physiques, hors murs. Les limites de mémoire
---produisent un diagnostic exploitable sans renvoyer un index tronqué.
---@param meshes {name:string, key:string, mesh:kn5.Mesh}[]
---@return table? index, table? err
function M.buildIndex(meshes)
  local ok,result,err=pcall(buildIndex,meshes)
  if ok then return result,err end
  if result==INDEX_LIMIT then return nil,INDEX_LIMIT end
  error(result,0)
end

---Surface sous le point (x, z), à la hauteur la plus proche de y (nil : aucune surface à MAX_DY_M), et la
---hauteur de cette surface au point.
---@param index table
---@return string? key
---@return number? height
function M.surfaceAt(index, x, y, z, maxHeight)
  local P, L = index.P, index.list
  local best, bd, bh = nil, maxHeight or M.MAX_DY_M, nil
  local size=M.CELL_M
  for level=0,index.levels or 0 do
    local ck=level*LEVEL_STRIDE+cellKey(math.floor(x/size),math.floor(z/size))
    local first=index.start[ck]
    if first then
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
            if dy<bd or (dy==bd and best and t<best) then
              best, bd, bh = t, dy, h
            end
          end
        end
      end
    end
    size=size*LEVEL_SCALE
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

-- Une rangée de sondes reste dans une seule case de 4 m. Les cases plus
-- grossières ont le même alignement, donc la liste des triangles reste fixe.
-- Rejeter une face quand les deux extrémités sont du même côté extérieur.
-- L'interpolation est refaite à chaque point pour retenir l'étage le plus proche.
local function probeCell(index,ck,y,xs,zs,heights,hits,last)
  local first=index.start[ck]
  if not first then return end
  local P,L=index.P,index.list
  local x0,z0,x1,z1=xs[0],zs[0],xs[last],zs[last]
  for k=first,first+index.count[ck]-1 do
    local t=L[k]
    local o=t*9
    local ax,ay,az=P[o],P[o+1],P[o+2]
    local bx,by,bz=P[o+3],P[o+4],P[o+5]
    local cx,cy,cz=P[o+6],P[o+7],P[o+8]
    local a,b,c,d=bz-cz,cx-bx,cz-az,ax-cx
    local det=a*d+b*(az-cz)
    if math.abs(det)>1e-9 then
      local u0,v0=(a*(x0-cx)+b*(z0-cz))/det,(c*(x0-cx)+d*(z0-cz))/det
      local u1,v1=(a*(x1-cx)+b*(z1-cz))/det,(c*(x1-cx)+d*(z1-cz))/det
      if math.abs(det)<1e-4 or (math.max(u0,u1)>=-2e-6 and math.max(v0,v1)>=-2e-6
          and math.min(u0+v0,u1+v1)<=1.000002) then
        for i=0,last do
          local dx,dz=xs[i]-cx,zs[i]-cz
          local u,v=(a*dx+b*dz)/det,(c*dx+d*dz)/det
          local w=1-u-v
          if u>=-1e-6 and v>=-1e-6 and w>=-1e-6 then
            local dy=math.abs(u*ay+v*by+w*cy-y)
            if dy<heights[i] or (dy==heights[i] and t<hits[i]) then
              hits[i],heights[i]=t,dy
            end
          end
        end
      end
    end
  end
end

-- Le tampon n'est utilisé qu'entre deux points de reprise. Aucune allocation par sonde.
local function probe(index,broad,x,y,z,dx,dz)
  local ray={n=0,full=true}
  if not index.strip then
    index.strip={ffi.new('double[64]'),ffi.new('double[64]'),ffi.new('double[64]'),ffi.new('int32_t[64]')}
  end
  local xs,zs,heights,hits=index.strip[1],index.strip[2],index.strip[3],index.strip[4]
  local step,size=M.STEP_M,M.CELL_M
  local steps=math.floor(M.RANGE_M/step)
  local k,lastKey=0,nil
  while k<steps do
    local t=k*step
    local u,v=x+dx*t,z+dz*t
    local gx,gz=math.floor(u/size),math.floor(v/size)
    local x0,z0=gx*size,gz*size
    local length=0
    repeat
      xs[length],zs[length],heights[length],hits[length]=u,v,M.MAX_DY_M,-1
      k,length=k+1,length+1
      t=k*step
      u,v=x+dx*t,z+dz*t
    until length==64 or k==steps or u<x0 or u>=x0+size or v<z0 or v>=z0+size
    for level=0,index.levels or 0 do
      probeCell(index,level*LEVEL_STRIDE+cellKey(gx,gz),y,xs,zs,heights,hits,length-1)
      gx,gz=math.floor(gx/LEVEL_SCALE),math.floor(gz/LEVEL_SCALE)
    end
    for i=0,length-1 do
      local id=hits[i]
      local key=id>=0 and index.names[index.kid[id]]
      if not key or not broad[key] then ray.full=false;return ray end
      if key==lastKey then
        ray[ray.n*2]=ray[ray.n*2]+1
      else
        ray.n=ray.n+1
        ray[ray.n*2-1],ray[ray.n*2]=key,1
        lastKey=key
      end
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

---Rayons gauche et droit au point, sondés sur toutes les surfaces candidates (à lire ensuite avec M.edgeIn).
---@param re table   -- résultat de M.compute
---@return table left, table right
function M.raysAt(re, x, y, z, nx, nz)
  return probe(re.index, re.broad, x, y, z, nx, nz), probe(re.index, re.broad, x, y, z, -nx, -nz)
end

---Distance au bord d'un rayon pour un ensemble de surfaces (nil : non mesurable).
---@param ray table
---@param set table
---@return number?
function M.edgeIn(ray, set)
  return edgeFor(ray, set)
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
  local keys=M.layoutKeys(opts.acRoot,opts.circuitDir,opts.layoutDir)
  -- Use conventional numeric mesh names when surfaces.ini is packed or incomplete.
  -- These keys are never treated as declared IS_VALID_TRACK boundaries.
  for _,k in ipairs({'ROAD','ASPHALT','ASPH','TARMAC','TRACK','PITLANE','PIT','KERB','CURB',
    'RUMBLE','KURB','GRASS','GRAVEL','SAND','WALL'}) do
    local off=k=='GRASS' or k=='GRAVEL' or k=='SAND' or k=='WALL'
    if not keys[k] then
      keys[k]={friction=off and 0.4 or 0.96,valid=false,declared=false,inferred=true,damping=0}
    end
  end
  -- A declared prefix takes priority over a more specific fallback name.
  local declared={}
  for k,v in pairs(keys) do if not v.inferred then declared[k]=v end end
  local known,fallback=M.keyMatcher(declared),M.keyMatcher(keys)
  local function match(name) return known(name) or fallback(name) end
  local anchors,failed,partial={},{},false
  local walls,doors={},{}
  local function door(name)
    local n=name:upper()
    return n:find('GARAGE') and (n:find('DOOR') or n:find('PORTE')) or n:find('PIT[_%- ]*DOOR')
  end
  local function want(name)
    return match(name)~=nil or name:upper():match('^%d+WALL')~=nil or door(name)~=nil
  end
  local files,skipped=M.modelFiles(opts.circuitDir,opts.circuit,opts.layout,want)
  local meshes = {}
  for _, f in ipairs(files) do
    platform.yield()
    local res = kn5.load(f,want)
    -- Une lecture incomplète permet l'affichage, jamais la correction des bords.
    if not res then failed[#failed+1]=paths.basename(f) end
    if res then
      if res.partial then partial=true end
      for name,v in pairs(res.anchors or {}) do
        if anchors[name] then partial=true end
        anchors[name]=v
      end
      for _,p in ipairs(res.doors or {}) do doors[#doors+1]=p end
      for _, m in ipairs(res.meshes) do
        local k=match(m.name)
        if k=='WALL' or m.name:upper():match('^%d+WALL') then
          walls[#walls+1]=m
        elseif k then
          meshes[#meshes+1]={name=m.name,key=k,mesh=m}
        elseif door(m.name) and m.n>2 and m.n<100000 then
          local x,z,y,X,Z=math.huge,math.huge,math.huge,-math.huge,-math.huge
          for i=0,m.n-1 do
            local v=m.v[i]
            x,y,z=math.min(x,v.x),math.min(y,v.y),math.min(z,v.z)
            X,Z=math.max(X,v.x),math.max(Z,v.z)
          end
          local width=((X-x)^2+(Z-z)^2)^0.5
          if width>=2 and width<=9 then doors[#doors+1]={x=(x+X)/2,y=y,z=(z+Z)/2} end
        end
      end
    end
  end
  if #meshes == 0 then
    if not next(declared) then return nil,{key='edges.err.noSurfaces'} end
    return nil, { key = 'edges.err.noPhysics' }
  end
  report(0.1, 'edges.job.index')
  local present={}
  for _,mesh in ipairs(meshes) do present[mesh.key]=true end
  for k,v in pairs(keys) do if v.inferred and not present[k] then keys[k]=nil end end
  local index,reason=M.buildIndex(meshes)
  if not index then return nil,reason end
  if index.n==0 then return nil,{key='edges.err.noPhysics'} end
  partial=partial or index.excluded>0 or #skipped>0 or #failed>0
  if not origin then
    local b={math.huge,math.huge,-math.huge,-math.huge}
    for i=0,index.n-1 do
      local k=index.names[index.kid[i]]
      local props=keys[k]
      if props and (props.valid or props.friction>=0.85) then
        local v,j=index.P,i*9
        b[1]=math.min(b[1],v[j],v[j+3],v[j+6])
        b[2]=math.min(b[2],v[j+2],v[j+5],v[j+8])
        b[3]=math.max(b[3],v[j],v[j+3],v[j+6])
        b[4]=math.max(b[4],v[j+2],v[j+5],v[j+8])
      end
      if i%8192==0 then platform.yield() end
    end
    if b[1]==math.huge then return nil,{key='edges.err.noPhysics'} end
    return {index=index,keys=keys,bounds=b,anchors=anchors,usable=false,partial=partial,
      walls=walls,doors=doors,skippedModels=skipped,failedModels=failed}
  end
  local inferred=index.excluded>0
  for i = #meshes, 1, -1 do meshes[i] = nil end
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
      if keys[k].inferred then inferred=true end
      local f = keys[k].friction
      lineFloor = lineFloor and math.min(lineFloor, f) or f
      lineCeil = lineCeil and math.max(lineCeil, f) or f
    end
  end
  local cands = M.candidates(keys, lineFloor, lineCeil)
  if #cands == 0 then
    return {index=index,keys=keys,origin=origin,anchors=anchors,walls=walls,doors=doors,usable=false,
      share=0,surfaces={},partial=partial,skippedModels=skipped,failedModels=failed}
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
      -- route des tracés « freeroam » AE) ou déclarées voie des stands (IS_PITLANE=1 : parkings et aires des stands
      -- longés par la ligne du BTGB, 21/12/2026). Compter aussi les rayons traversant d'autres surfaces faisait
      -- choisir des ensembles trop larges (hors-piste goudronné de Mexico, trottoirs de Barcelona city ; étalonnage
      -- 18/12/2026).
      local function covered(ray)
        if edgeFor(ray, c.set) then
          return true
        end
        if ray.n == 0 or not ray.full then
          return false
        end
        for j = 1, ray.n do
          local k = ray[j * 2 - 1]
          if not lineKeys[k] and not (keys[k] and keys[k].pitlane) then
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
    -- Keep the physical index available to map and explicit limits analysis.
    -- No inferred edges are offered to F15/F17 without a reliable comparison.
    return {index=index,keys=keys,origin=origin,usable=false,share=0,surfaces={},
      skippedModels=skipped,failedModels=failed,anchors=anchors,walls=walls,
        doors=doors,partial=partial}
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
    inferred=inferred,
    usable = not partial and not inferred
      and (basis == 'track' or (best.median ~= nil and best.median <= M.QUALITY_MEDIAN_MAX_M)),
    skippedModels = skipped, failedModels=failed, anchors=anchors, walls=walls, doors=doors,
    partial=partial,
    origin = origin,
    left = left,
    right = right,
    cands = cands, -- ensembles candidats (D21 choisit celui qui reproduit les bords d'origine)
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
  local circuitDir=layout.dir and ((layout.layout or '')=='' and layout.dir or paths.dirname(layout.dir))
    or paths.join(tracksDir,layout.circuit)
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
