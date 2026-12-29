-- Vue réelle de la carte 2D (PDR §10.2c, v1.2) : photo du circuit vu d'en haut, prise dans la scène que le jeu a
-- déjà chargée (ac.GeometryShot, caméra orthogonale verticale), avec ses propres matières. Le circuit reste
-- intact. Seul l'état d'essai du shader est enregistré dans les réglages de l'app.
--
-- Arbres masqués par défaut (demande de l'utilisateur, 18/12/2026 ; case « Arbres » de l'éditeur) : les maillages
-- de végétation (shader ksTree ou ksGrass, ou nom commençant par « tree ») sont retirés de la scène photographiée,
-- et le plan de coupe proche est placé à CLEAR_M au-dessus des surfaces de piste de chaque tuile
-- (track_surfaces.heightRange) : toits, ponts et passerelles au-dessus de la piste sont coupés aussi ; dessous, le
-- fond généré (surface_map) reste visible. Arbres affichés : scène entière, coupe à CLEAR_TREES_M.
-- Prise de vue par tuiles de TILE_MAX_M nominalement (coupe assez locale sur un circuit en pente).
-- L'orientation de l'image n'est pas supposée : chaque tuile est replacée d'après les matrices de vue et de
-- projection de la prise (coordonnées de texture de trois points du monde), donc sans erreur de sens ni miroir.
--
-- Deux textures, comme le fond généré : vue d'ensemble (OVERVIEW_MAX_PX), et au zoom une texture de la zone visible
-- à la résolution de l'écran, reprise SETTLE_S après le dernier mouvement. TILES_PER_FRAME tuiles par image.
-- Sans ac.GeometryShot (tests hors jeu, anciennes versions de CSP), le calque est indisponible.
local atomic = require('src/core/atomic')
local log = require('src/core/log')
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local ts = require('src/core/track_surfaces')

local M = {}

M.OVERVIEW_MAX_PX = 3072 -- px, grand côté de la vue d'ensemble
M.OVERVIEW_MAX_AREA = 6e6 -- px², surface de la vue d'ensemble au plus
M.OVERVIEW_MIN_MPP = 0.1 -- m/px
M.OVERVIEW_MIPS = 5
M.DETAIL_MAX_PX = 2048 -- px, grand côté de la texture de détail
M.DETAIL_GAIN = 1.5 -- détail dès que l'écran est 1,5 fois plus fin que la vue d'ensemble
M.DETAIL_MARGIN = 0.1 -- part de la zone visible ajoutée de chaque côté
M.COVER_TOL = 1.25
M.SETTLE_S = 0.18 -- s sans mouvement avant de reprendre le détail
M.TILE_MAX_M = 64 -- m, côté d'une tuile au plus (coupe au-dessus de la piste assez locale)
M.TILE_MAX_PX = 256 -- px, côté d'une tuile dans la texture au plus
M.SUPERSAMPLE = 2 -- prise de vue à 2 fois la résolution de la texture (bords plus lisses), 512 px au plus
M.SHOT_MAX_PX = 512
M.PAD_PX = 2 -- px de marge prise autour de chaque tuile (pas de bord échantillonné)
M.TILES_PER_FRAME = 3 -- tuiles par image au plus
-- s de prises par image au plus (temps processeur ; le rendu GPU n'y est pas compté). Mesuré en jeu (18/12/2026,
-- Nordschleife) : 1 à 2,5 ms par tuile ; à 3 ms, un détail de 170 tuiles prenait 2,4 s. Le détail n'est pris que
-- vue immobile. Le budget est vérifié après chaque prise.
M.TILES_S = 0.0012
M.DETAIL_TILES_S = 0.0012
M.CLEAR_M = 3 -- m gardés au-dessus du haut des surfaces de piste de la tuile (arbres masqués)
M.CLEAR_TREES_M = 60 -- m gardés quand les arbres sont affichés
M.TREE_FILTERS = { 'shader:ksTree', 'shader:ksGrass', 'tree?', 'TREE?', 'Tree?' }
M.NEAR_M = 0.5 -- m entre la caméra et le plan de coupe
M.BELOW_M = 40 -- m gardés sous le bas des surfaces de la tuile
M.LOG_DETAILS = 5
-- Zones hors piste (intérieur du circuit, parkings) : utiliser toute la plage d'altitudes connue.
-- Exposition automatique : prise sous éclairage neutre faible (rien ne sature), puis luminosité mesurée sur
-- CALIB_TILES tuiles de piste et courbe douce à la pose (gain, compression des hautes lumières, gamma).
M.AMBIENT = 1 -- éclairage neutre de la prise (CSP : 3 par défaut, sable et peinture saturés)
M.CALIB_TILES = 4
M.CALIB_GRID = 32 -- points lus par côté de prise
M.CALIB_TIMEOUT_S = 0.6 -- s d'attente d'une lecture de pixels
M.TONE_MID = 0.32 -- luminosité visée de la médiane (herbe, asphalte), 0 à 1
M.TONE_GAMMA = 1.6
M.TONE_WHITE = 2.5 -- valeur après gain rendue blanche (au-delà, saturée)
M.GAIN_MIN = 0.5
M.GAIN_MAX = 12
M.GAIN_DEFAULT = 3 -- sans mesure : équivalent de l'éclairage par défaut de CSP
-- Courbe de pose : x = couleur × gain ; Reinhard étendu (blanc à gWhite) puis gamma.
M.SHADER = [[float4 main(PS_IN pin) {
  float4 c = txShot.SampleLevel(samLinear, pin.Tex, 0);
  float3 x = c.rgb * gGain;
  float3 t = x * (1 + x / gWhite2) / (1 + x);
  return float4(pow(saturate(t), gInvGamma.xxx), c.a);
}]]

local raster = require('src/ui/map_canvas')
local clock, blit = raster.clock, raster.blit

local S = {}

-- Garde du shader de pose : un shader qui ne compile pas arrête le script sans erreur rattrapable (CSP). Fichier
-- marqué « trial » avant le premier usage de la session, « ok » après ; « trial » trouvé au lancement = arrêt
-- pendant l'essai précédent, pose sans shader désormais (éclairage par défaut de CSP).
M.GUARD_FILE = 'real_view_shader.txt'
local G = { dir = nil, blocked = false, checked = false }

---Dossier des réglages de l'app, où est noté l'essai du shader (nil : pas de garde, shader permis).
---@param dir string?
function M.setGuardDir(dir)
  G.dir = dir and paths.normalize(dir) or nil
  G.blocked, G.checked = false, false
  local path = G.dir and paths.join(G.dir, M.GUARD_FILE)
  local text = path and platform.exists(path) and platform.readFile(path) or nil
  if text and text:match('^trial') then
    G.blocked = true
    log.warn('realView.shaderDisabled', {})
  end
end

local function guardWrite(state)
  if G.dir and platform.dirExists(G.dir) then
    return atomic.write(G.dir, paths.join(G.dir, M.GUARD_FILE), state .. '\n')
  end
  return true
end

local function dispose(o)
  if o then
    pcall(function()
      o:dispose()
    end)
  end
end

local function disposePainter(p)
  if p then
    dispose(p.cv)
    dispose(p.shot)
  end
end

---Libère les textures et la prise de vue (changement de tracé, fermeture de l'app).
function M.reset()
  for _, k in ipairs({ 'ov', 'det', 'pending', 'old' }) do
    disposePainter(S[k])
  end
  S = {}
end

-- Independent height map for the live scene. No KN5 loader, surface classification
-- or inferred AI widths needed. Samples are spaced in metres and cached by caller.
function M.lineMap(fast,pit)
  if not fast or fast.n<2 then return nil end
  local h={cell=ts.HEIGHT_CELL_M,hi={},lo={},any={}}
  local map={n=1,lineFallback=true,heights=h,x0=math.huge,z0=math.huge,x1=-math.huge,z1=-math.huge}
  local function add(line)
    local n=math.min(100000,math.max(1,math.ceil(line.total/8)))
    for j=0,n do
      local x,y,z=line:pointAt(line.total*j/n)
      local k=ts.cellKey(math.floor(x/h.cell),math.floor(z/h.cell))
      -- Camera above both the highest and lowest known road heights in the tile.
      h.hi[k]=math.max(h.hi[k] or y,y)
      h.any[k]=h.hi[k]
      h.lo[k]=math.min(h.lo[k] or y,y)
      map.x0,map.z0=math.min(map.x0,x),math.min(map.z0,z)
      map.x1,map.z1=math.max(map.x1,x),math.max(map.z1,z)
    end
  end
  add(fast)
  if pit and pit.n>1 then add(pit) end
  return map
end

-- Le fond physique peut arriver après la première photo. Conserver la mosaïque
-- si elle couvre les surfaces, sinon élargir le cadre une seule fois.
function M.photoMap(current, physical, fast, pit)
  if current and not current.lineFallback then return current end
  if not physical or physical.n == 0 or not physical.heights then
    return current or M.lineMap(fast,pit)
  end
  local map = current or { n=1 }
  if current then
    local x0, z0 = current.x0 - 50, current.z0 - 50
    local x1, z1 = current.x1 + 50, current.z1 + 50
    local expand = physical.x0 < x0 or physical.z0 < z0 or physical.x1 > x1 or physical.z1 > z1
    map.x0, map.z0 = math.min(x0+20, physical.x0), math.min(z0+20, physical.z0)
    map.x1, map.z1 = math.max(x1-20, physical.x1), math.max(z1-20, physical.z1)
    if S.map==map and S.ov and expand then S.resize=true end
  else
    map.x0, map.z0, map.x1, map.z1 = physical.x0, physical.z0, physical.x1, physical.z1
  end
  map.heights, map.range, map.lineFallback = physical.heights, physical.range, nil
  return map
end

---La vue réelle est-elle possible dans ce jeu ?
---@return boolean
function M.available()
  return rawget(_G, 'ac') ~= nil
    and ac.GeometryShot ~= nil
    and ac.findNodes ~= nil
    and ui ~= nil
    and ui.ExtraCanvas ~= nil
    and ui.drawImageQuad ~= nil
end

-- Scène photographiée : le circuit entier, ou ses maillages moins la végétation. Si le retrait échoue ou ne laisse
-- rien, le circuit entier (la coupe en hauteur masque encore les arbres au-dessus de CLEAR_M).
local function findScene(trees)
  local root = ac.findNodes('trackRoot:yes')
  local ok, ref = pcall(function()
    -- Toujours des maillages (le nœud racine du circuit, essayé avec les arbres affichés, ne rendait presque rien).
    local all = root:findMeshes('?')
    if trees then
      return all:size() > 0 and all or nil
    end
    local before = all:size()
    for _, f in ipairs(M.TREE_FILTERS) do
      pcall(function()
        all:subtract(root:findMeshes(f))
      end)
    end
    if not S.loggedTrees then
      S.loggedTrees = true
      log.info('realView.trees', { meshes = before, kept = all:size() })
    end
    return all:size() > 0 and all or nil
  end)
  if ok and ref then return ref end
  -- Some mods use mesh names resembling vegetation. Try all circuit meshes again
  -- before falling back to the scene root.
  local allOk,all=pcall(function()
    local meshes=root:findMeshes('?')
    return meshes:size()>0 and meshes or nil
  end)
  return allOk and all or root
end

local function scene(trees)
  local k=trees and 'fullScene' or 'cleanScene'
  if not S[k] then S[k]=findScene(trees) end
  return S[k]
end

-- Prise de vue réutilisée pour toutes les tuiles d'une texture.
local function newShot(px)
  local ok, shot = pcall(function()
    local success,sh=pcall(function() return ac.GeometryShot(scene(S.trees or S.forceAll),vec2(px,px),1,false) end)
    if not success or not sh then sh=ac.GeometryShot(scene(true),vec2(px,px),1,false) end
    for _, f in ipairs({
      function()
        sh:setClearColor(rgbm(0, 0, 0, 0))
      end,
      function()
        sh:setOpaqueAlphaFix(true)
      end,
      function()
        sh:setTransparentPass(true)
      end,
      function()
        sh:setMaxLayer(5)
      end,
      function()
        if S.shade then
          sh:setAmbientColor(rgbm(M.AMBIENT, M.AMBIENT, M.AMBIENT, 1))
        end
      end,
    }) do
      pcall(f)
    end
    return sh
  end)
  return ok and shot or nil
end

-- Texture et liste des tuiles d'une zone monde, à mpp m/px. Seules les tuiles où le modèle physique a des surfaces
-- fournissent les hauteurs de référence de la mosaïque.
local function prioritize(tiles,view,x0,z0,mpp)
  -- Afficher d'abord la portion demandée sans supprimer les tuiles hors cadre.
  local left, top, right, bottom = raster.visible(view)
  for _, tile in ipairs(tiles) do
    local x, z = x0+tile.tx*mpp, z0+tile.ty*mpp
    local dx, dz = x+tile.tw*mpp/2-view.cx, z+tile.th*mpp/2-view.cz
    local visible = x <= right and z <= bottom and x+tile.tw*mpp >= left and z+tile.th*mpp >= top
    tile.rank = (visible and 0 or 2) + (tile.surf and 0 or 1)
    tile.distance = dx*dx + dz*dz
  end
  table.sort(tiles, function(a,b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    if a.distance ~= b.distance then return a.distance < b.distance end
    return a.i < b.i
  end)
end

-- Le déplacement change la priorité des tuiles restantes, sans relancer la capture.
local function refocus(p,v)
  if not p.tiles or #p.tiles-p.pos<8 then return end
  if p.cx~=v.cx or p.cz~=v.cz or p.zoom~=v.k or p.rot~=v.rot then
    p.cx,p.cz,p.zoom,p.rot=v.cx,v.cz,v.k,v.rot
    p.refocusAt=clock()+0.10
  elseif p.refocusAt and clock()>=p.refocusAt then
    p.refocusAt=nil
    local pending={}
    for i=p.pos+1,#p.tiles do pending[#pending+1]=p.tiles[i] end
    prioritize(pending,v,p.x0,p.z0,p.mpp)
    p.pos,p.tiles=0,pending
  end
end

local function painter(view, map, x0, z0, x1, z1, mpp, mips)
  local w = math.max(1, math.ceil((x1 - x0) / mpp))
  local h = math.max(1, math.ceil((z1 - z0) / mpp))
  local okc, cv = pcall(ui.ExtraCanvas, vec2(w, h), mips or 1)
  if not okc or not cv then
    return nil
  end
  pcall(function()
    cv:clear(rgbm(0, 0, 0, 0))
  end)
  if S.shade == nil then
    S.shade = cv.updateWithShader ~= nil and not G.blocked
  end
  -- Keep the number of scene renders bounded even on very large tracks.
  local tpx = math.max(8, math.ceil(math.max(w,h)/26), math.min(M.TILE_MAX_PX, math.floor(M.TILE_MAX_M / mpp)))
  local spx = math.min(M.SHOT_MAX_PX, (tpx + 2 * M.PAD_PX) * M.SUPERSAMPLE)
  local shot = newShot(spx)
  if not shot then
    dispose(cv)
    return nil
  end
  local tiles = M.tiles(map, x0, z0, w, h, mpp, tpx)
  if #tiles==0 then dispose(cv); dispose(shot); return nil end
  prioritize(tiles,view,x0,z0,mpp)
  return {
    cv = cv,
    cx=view.cx,cz=view.cz,zoom=view.k,rot=view.rot,
    shot = shot,
    w = w,
    h = h,
    x0 = x0,
    z0 = z0,
    x1 = x0 + w * mpp,
    z1 = z0 + h * mpp,
    mpp = mpp,
    tpx = tpx,
    spx = spx,
    tiles = tiles, total=#tiles, painted=0, missing=0,
    pos = 0,
    t0 = clock(),
  }
end

---Tuiles d'une texture de w × h px à mpp m/px : celles où le modèle physique a des surfaces (surf = true), puis
---les autres à la hauteur maximale du circuit.
---@param map track_surfaces.Map
---@param x0 number
---@param z0 number
---@param w integer
---@param h integer
---@param mpp number
---@param tpx integer  -- côté d'une tuile, px
---@return table[]     -- {tx, ty, tw, th, top, bot, surf, i}
function M.tiles(map, x0, z0, w, h, mpp, tpx)
  local nx, ny = math.ceil(w / tpx), math.ceil(h / tpx)
  if not map.range and map.heights then
    local low,high=math.huge,-math.huge
    for k,y in pairs(map.heights.any) do
      low,high=math.min(low,map.heights.lo[k] or y),math.max(high,y)
    end
    if low<=high then map.range={low,high} end
  end
  -- Une tuile hors piste utilise directement l'enveloppe verticale globale.
  -- Un seul passage, y compris si tout le cadre est dans le champ intérieur.
  local tiles = {}
  local sparse = ts.sparseTileHeights(map.heights, x0, z0, w, h, mpp, tpx)
  for j = 0, ny - 1 do
    for i = 0, nx - 1 do
      local tx, ty = i*tpx, j*tpx
      local tw, th = math.min(tpx, w-tx), math.min(tpx, h-ty)
      local x, z = x0+tx*mpp, z0+ty*mpp
      local top, bot
      if sparse then
        local r = sparse[j * nx + i]
        if r then top, bot = r.high or r.any, r.low end
      else
        top, bot = ts.heightRange(map, x, z, x+tw*mpp, z+th*mpp)
      end
      if top or map.range then
        tiles[#tiles+1] = {
          tx=tx, ty=ty, tw=tw, th=th, top=top or map.range[2], bot=bot or map.range[1],
          surf=top~=nil, i=j*nx+i,
        }
      end
    end
  end
  return tiles
end

---Gain d'exposition d'après les luminosités mesurées (0 à 1, prises sous éclairage faible) : médiane amenée à
---TONE_MID après la courbe, hautes lumières (98e centile) jamais au-delà du blanc. Trie lums sur place.
---@param lums number[]
---@return number
function M.exposure(lums)
  if #lums == 0 then
    return M.GAIN_DEFAULT
  end
  table.sort(lums)
  local function q(f)
    return lums[math.max(1, math.min(#lums, math.floor(f * #lums + 0.5)))]
  end
  local p50, p98 = q(0.5), q(0.98)
  -- Valeur linéaire visée : inverse du gamma puis de Reinhard (terme de blanc négligé).
  local y = M.TONE_MID ^ M.TONE_GAMMA
  local g = p50 > 1e-4 and (y / (1 - y)) / p50 or M.GAIN_MAX
  if p98 > 1e-4 then
    g = math.min(g, M.TONE_WHITE / p98)
  end
  return math.max(M.GAIN_MIN, math.min(M.GAIN_MAX, g))
end

-- La prise orthographique est centrée par aim(). CSP peut décaler l'origine
-- graphique. Seuls les axes de la matrice servent à orienter les tuiles.
local function orientation(shot,side)
  local view,proj=shot:viewMatrix(),shot:projectionMatrix()
  local function axis(x,z)
    if view.transformVector and proj.transformVector then
      local p=proj:transformVector(view:transformVector(vec3(x,0,z)))
      return p.x/2,-p.y/2
    end
    local a=proj:transformPoint(view:transformPoint(vec3(0,0,0)))
    local b=proj:transformPoint(view:transformPoint(vec3(x,0,z)))
    return (b.x-a.x)/2,(a.y-b.y)/2
  end
  local ux,vx=axis(side,0)
  local uz,vz=axis(0,side)
  local kx,kz=math.sqrt(ux*ux+vx*vx),math.sqrt(uz*uz+vz*vz)
  if not (kx>=0.4 and kx<=1.1 and kz>=0.4 and kz<=1.1 and math.abs(ux*uz+vx*vz)<0.001) then return nil end
  return {ux,vx,uz,vz}
end

-- Photographie une tuile (sans la poser) ; renvoie le succès, puis le côté pris et le centre.
local function aim(p, t)
  local mpp, pad = p.mpp, M.PAD_PX * p.mpp
  local wx0, wz0 = p.x0 + t.tx * mpp, p.z0 + t.ty * mpp
  local tw, th = t.tw * mpp, t.th * mpp
  -- Zone carrée prise (la prise est carrée), centrée sur la tuile, marge comprise.
  local side = math.max(tw, th) + 2 * pad
  local cx, cz = wx0 + tw / 2, wz0 + th / 2
  -- Extrapolated heights are unreliable away from the road, especially
  -- on hilly circuits. Use the complete vertical envelope off track.
  local high,low=t.top,t.bot
  if (not t.surf or (t.tries or 0)>0) and S.map.range then
    high,low=S.map.range[2],S.map.range[1]
  end
  local clearance=(S.trees or (t.tries or 0)>0) and M.CLEAR_TREES_M or (t.surf and M.CLEAR_M or 25)
  local top = high + clearance
  local camY = top + M.NEAR_M
  local depth = camY - (low - M.BELOW_M)
  local ok,rendered = pcall(function()
    p.shot:setClippingPlanes(M.NEAR_M, depth)
    p.shot:setOrthogonalParams(vec2(side, side), depth)
    return p.shot:update(vec3(cx, camY, cz), vec3(0, -1, 0), vec3(0, 0, -1), 0)
  end)
  return ok and rendered~=false, side, cx, cz
end

-- Photographie une tuile et la pose dans la texture.
local function shootTile(p, t)
  local mpp = p.mpp
  local wx0, wz0 = p.x0 + t.tx * mpp, p.z0 + t.ty * mpp
  local tw, th = t.tw * mpp, t.th * mpp
  local ok, side, cx, cz = aim(p, t)
  if not ok then
    return false
  end
  if p.orientationShot~=p.shot then
    local measured,axes=pcall(orientation,p.shot,side)
    if measured and axes then
      S.basis=axes
      p.orientationShot=p.shot
    elseif not S.loggedBadUv then
      S.loggedBadUv=true
      log.warn('realView.uvRejected', {detail=tostring(axes)})
    end
  end
  local b=S.basis or {1,0,0,1}
  local m={0.5,0.5,b[1]/side,b[2]/side,b[3]/side,b[4]/side}
  if not S.loggedUv then
    S.loggedUv = true
    log.info('realView.uv', {
      dudx = m[3] * side,
      dvdx = m[4] * side,
      dudz = m[5] * side,
      dvdz = m[6] * side,
      fallback = S.basis == nil,
    })
  end
  local function uv(x, z)
    local dx, dz = x - cx, z - cz
    return vec2(m[1] + m[3] * dx + m[5] * dz, m[2] + m[4] * dx + m[6] * dz)
  end
  local px0, py0, px1, py1 = t.tx, t.ty, t.tx + t.tw, t.ty + t.th
  local ex, ez = wx0 + tw, wz0 + th
  -- Pose avec la courbe d'exposition : rectangle de la prise aligné sur les axes (cas d'une caméra verticale).
  local axis = math.abs(m[4]) <= 1e-3 * math.abs(m[3]) and math.abs(m[5]) <= 1e-3 * math.abs(m[6])
  if S.shade and axis then
    if not G.checked then
      -- Essai noté avant la première compilation (sans dossier de réglages inscriptible : essai sans garde).
      local okw, e = guardWrite('trial')
      if not okw then
        log.warn('realView.guardWrite', { detail = tostring(e) })
      end
    end
    local applied=p.cv:updateWithShader({
      p1 = vec2(px0, py0),
      p2 = vec2(px1, py1),
      uv1 = uv(wx0, wz0),
      uv2 = uv(ex, ez),
      textures = { txShot = p.shot },
      values = {
        gGain = S.gain or M.GAIN_DEFAULT,
        gWhite2 = M.TONE_WHITE * M.TONE_WHITE,
        gInvGamma = 1 / M.TONE_GAMMA,
      },
      shader = M.SHADER,
    })
    if applied==false then return false end
    if not G.checked then
      G.checked = true
      guardWrite('ok')
    end
    return true
  end
  if S.shade and not S.loggedRotated then
    S.loggedRotated = true
    log.warn('realView.rotated', { dvdx = m[4] * side, dudz = m[5] * side })
  end
  -- ExtraCanvas:update peut rendre le canevas sans exécuter le dessin.
  local drawn = false
  local applied=p.cv:update(function()
    ui.drawImageQuad(
      p.shot,
      vec2(px0, py0),
      vec2(px1, py0),
      vec2(px1, py1),
      vec2(px0, py1),
      rgbm(1, 1, 1, 1),
      uv(wx0, wz0),
      uv(ex, wz0),
      uv(ex, ez),
      uv(wx0, ez)
    )
    drawn = true
  end)
  return drawn and applied~=false
end

-- Luminosités (0 à 1) d'une grille de points opaques de la prise.
local function sample(data, lums)
  local size = data:size()
  local col = rgbm(0, 0, 0, 0)
  local n = M.CALIB_GRID
  for j = 0, n - 1 do
    for i = 0, n - 1 do
      data:colorTo(col, math.floor((i + 0.5) * size.x / n), math.floor((j + 0.5) * size.y / n))
      if col.mult >= 0.5 then
        lums[#lums + 1] = 0.2126 * col.r + 0.7152 * col.g + 0.0722 * col.b
      end
    end
  end
end

-- Étalonnage de l'exposition sur des tuiles de piste réparties sur le circuit, une lecture de pixels à la fois ;
-- vrai quand le gain est fixé.
local function calibrate(p)
  local c = S.calib
  if not c then
    c = { lums = {}, picks = {}, idx = 0 }
    local surf = {}
    for _, t in ipairs(p.tiles) do
      if t.surf then
        surf[#surf + 1] = t
      end
    end
    local n = math.min(M.CALIB_TILES, #surf)
    for i = 1, n do
      c.picks[i] = surf[math.floor((i - 0.5) * #surf / n) + 1]
    end
    S.calib = c
  end
  if c.waiting then
    if clock() - c.since > M.CALIB_TIMEOUT_S then
      c.waiting, c.idx = false, #c.picks
    end
    return false
  end
  if c.idx < #c.picks and p.shot.accessData then
    c.idx = c.idx + 1
    if aim(p, c.picks[c.idx]) then
      c.waiting, c.since = true, clock()
      local ok = pcall(function()
        p.shot:accessData(function(err, data)
          c.waiting = false
          if not err and data then
            pcall(sample, data, c.lums)
            dispose(data)
          end
        end)
      end)
      if not ok then
        c.waiting, c.idx = false, #c.picks
      end
    end
    return false
  end
  local n = #c.lums
  S.gain = M.exposure(c.lums)
  log.info('realView.exposure', {
    gain = S.gain,
    samples = n,
    p50 = n > 0 and c.lums[math.max(1, math.floor(n * 0.5 + 0.5))] or -1,
    p98 = n > 0 and c.lums[math.max(1, math.floor(n * 0.98 + 0.5))] or -1,
  })
  return true
end

-- Prend les tuiles suivantes ; vrai quand la texture est complète.
local function step(p)
  if p.done then
    return true
  end
  if not raster.claim(true) then return false end
  if S.shade and not S.gain and not calibrate(p) then
    return false
  end
  local t0=clock()
  local last=math.min(#p.tiles,p.pos+raster.shots(M.TILES_PER_FRAME))
  for i=p.pos+1,last do
    local tile=p.tiles[i]
    local ok,done=pcall(shootTile,p,tile)
    p.pos=i
    if not tile.tries then p.visited=(p.visited or 0)+1 end
    if ok and done then
      p.painted=p.painted+1
      p.consecutive=0
    else
      tile.tries=(tile.tries or 0)+1
      p.consecutive=(p.consecutive or 0)+1
      if tile.tries<=2 then
        p.tiles[#p.tiles+1]=tile
      else
        p.missing=p.missing+1
        p.lost=p.lost or {}
        p.lost[#p.lost+1]=tile
      end
      if not p.warned then
        log.warn('realView.retry',{tile=tile.i,reason=tostring(done)})
        p.warned=true
      end
      -- A broken shader or camera must not poison the remaining tiles.
      if S.shade and (not ok or p.consecutive==3) then
        S.shade=false
        G.blocked=true
      end
      if p.consecutive==3 and not p.rebuilt then
        S.forceAll=true
        local replacement=newShot(p.spx)
        if replacement then dispose(p.shot); p.shot=replacement end
        p.rebuilt=true
      end
      -- Une série de tuiles impossibles près du centre ne condamne pas les autres.
      -- En cas de panne générale, arrêter après un passage complet et les reprises
      -- des premières prises effectuées avant la reconstruction de la caméra.
      if p.painted==0 and p.visited==p.total and p.consecutive>=math.max(12,p.total+3) then
        p.failed=true
        return true
      end
    end
    if clock()-t0>raster.budget(p.budget or M.TILES_S) then break end
  end
  if p.pos>=#p.tiles then
    if p.painted==0 then p.failed=true;return true end
    if p.missing>0 then log.warn('realView.missing',{n=p.missing}) end
    pcall(function()
      p.cv:mipsUpdate()
    end)
    disposePainter({ shot = p.shot })
    p.shot,p.orientationShot = nil,nil
    p.done = true
    p.tiles = nil
    return true
  end
  if not p.budget and p.painted>0 and (not p.lastMip or p.painted-p.lastMip>=12) then
    pcall(function() p.cv:mipsUpdate() end)
    p.lastMip=p.painted
  end
  return false
end

local function currentPainter(map)
  if S.map~=map then return nil end
  if S.ov and (not S.ov.done or S.ov.missing>0) then return S.ov end
  return S.pending or S.ov
end

function M.progress(map)
  local p=currentPainter(map)
  if p then return p.painted,p.total,p.missing end
end

-- Le clic est traité par le rendu, dans le contexte de capture.
function M.retry(map)
  if map and S.map==map and S.failed then
    M.reset()
    return
  end
  if not map or S.map~=map then return end
  if S.ov and S.ov.done and S.ov.lost then S.ov.retry=true end
  if S.pending and S.pending.done and S.pending.lost then S.pending.retry=true end
  S.detFailed=false
end

local function retryLost(p)
  if not p or not p.retry then return end
  p.retry=nil
  local shot=newShot(p.spx)
  if not shot then return end
  for _,tile in ipairs(p.lost) do tile.tries=0 end
  p.tiles,p.pos,p.shot,p.lost=p.lost,0,shot,nil
  p.done,p.failed,p.missing,p.consecutive,p.rebuilt=false,nil,0,0,false
  p.t0=clock()
end

---Arrête la vue réelle après une erreur (le fond généré reprend sa place) ; notée une fois dans le journal.
---@param err any
function M.fail(err)
  if not S.failed then
    log.warn('realView.error', { detail = tostring(err) })
  end
  for _, k in ipairs({ 'ov', 'det', 'pending', 'old' }) do
    disposePainter(S[k])
    S[k] = nil
  end
  S.failed = true
end

---État de la vue réelle : 'loading', 'ready', 'partial' ou 'none'.
---@param map track_surfaces.Map?  -- triangles classés (hauteurs), nil tant qu'ils ne sont pas prêts
---@return string
function M.state(map)
  if not M.available() or (S.map==map and S.failed) then
    return 'none'
  end
  if S.map == map and S.ov and S.ov.done and not S.resize then
    if S.ov.missing>0 or S.detFailed or (S.pending and S.pending.done and S.pending.missing>0) then return 'partial' end
    if S.pending then return 'loading' end
    return 'ready'
  end
  return 'loading'
end

---Dessine la vue réelle dans la vue (après le fond généré, avant les lignes).
---@param view view2d.View
---@param map track_surfaces.Map  -- triangles classés du circuit (hauteurs, emprise)
---@param trees boolean?           -- arbres affichés (par défaut masqués)
function M.draw(view, map, trees)
  trees = trees == true
  if S.map ~= map then
    M.reset()
    S.map, S.trees = map, trees
  elseif S.trees ~= trees or S.resize then
    -- L'aperçu précédent reste visible pendant le remplacement.
    local old = (S.ov and S.ov.done) and S.ov or S.old
    if not old and S.resize and S.ov and S.ov.painted>0 then
      old = S.ov
      dispose(old.shot)
      old.shot,old.orientationShot,old.tiles,old.lost = nil,nil,nil,nil
    end
    S.resize=nil
    for _, k in ipairs({ 'ov', 'det', 'pending', 'old' }) do
      if S[k] ~= old then
        disposePainter(S[k])
      end
      S[k] = nil
    end
    S.old, S.trees, S.loggedTrees, S.px = old, trees, nil, nil
    S.failed,S.forceAll,S.releaseOld=nil,nil,nil
    S.calib,S.gain,S.detFailed=nil,nil,nil
  end
  if not M.available() or not map or map.n == 0 or S.failed then
    return
  end
  if not S.ov then
    local m = map.lineFallback and 50 or 20
    local x0, z0, x1, z1 = map.x0 - m, map.z0 - m, map.x1 + m, map.z1 + m
    local ext = math.max(x1 - x0, z1 - z0)
    local mpp =
      math.max(M.OVERVIEW_MIN_MPP, ext / M.OVERVIEW_MAX_PX, math.sqrt((x1 - x0) * (z1 - z0) / M.OVERVIEW_MAX_AREA))
    S.ov = painter(view, map, x0, z0, x1, z1, mpp, M.OVERVIEW_MIPS)
    if not S.ov then S.ov=painter(view, map,x0,z0,x1,z1,mpp*2,1) end
    if not S.ov then
      disposePainter(S.old)
      S.old=nil
      S.failed = true
      log.warn('realView.failed', { mpp = mpp })
      return
    end
    log.info('realView.overview', { mpp = mpp, tiles = S.ov.total, tilePx = S.ov.tpx, shotPx = S.ov.spx })
  end
  retryLost(S.ov)
  if not S.ov.done then
    if S.old then
      blit(view, S.old)
    end
    refocus(S.ov,view)
    step(S.ov)
    if S.ov.failed then
      disposePainter(S.ov); S.ov=nil
      disposePainter(S.old)
      S.old=nil
      S.failed = true
      log.warn('realView.shotFailed', {})
      return
    end
    if S.ov.painted>0 then blit(view,S.ov) end
    if S.ov.done then
      if S.ov.missing==0 and S.old then S.releaseOld=true end
      log.info('realView.overviewDone', {
        s = clock() - S.ov.t0,
        tiles = S.ov.total,
        msPerTile = S.ov.total > 0 and (clock() - S.ov.t0) * 1000 / S.ov.total or 0,
      })
    end
    return
  end
  if S.releaseOld then disposePainter(S.old); S.old,S.releaseOld=nil,nil end
  if S.old then blit(view,S.old) end
  blit(view, S.ov)
  -- Détail au zoom, vue immobile.
  local create, keep, x0, z0, x1, z1, mpp = raster.crop(S, view, M)
  if S.pending and not keep then disposePainter(S.pending); S.pending=nil end
  if create == nil then
    if S.detFailed and S.det then blit(view, S.det) end
    return
  end
  if create and not S.pending then
    S.pending = painter(view, map, x0, z0, x1, z1, mpp, 1)
    if S.pending then
      S.pending.budget = M.DETAIL_TILES_S
    end
    S.detFailed = S.pending == nil
    S.logged = (S.logged or 0) + 1
    if S.detFailed then
      log.warn('realView.detailFailed', { mpp = mpp })
    elseif S.logged <= M.LOG_DETAILS then
      log.info('realView.detail', { mpp = mpp, tiles = #S.pending.tiles })
    end
  end
  retryLost(S.pending)
  if S.pending and not S.pending.done and step(S.pending) then
    if S.pending.failed then
      disposePainter(S.pending)
      S.detFailed = true
    elseif S.pending.missing>0 then
      -- Garder le détail complet et les tuiles valides jusqu'à la reprise.
      if S.det then blit(view,S.det) end
      blit(view,S.pending)
      return
    else
      if S.logged and S.logged <= M.LOG_DETAILS then
        log.info('realView.detailDone', { s = clock() - S.pending.t0 })
      end
      disposePainter(S.det)
      S.det = S.pending
    end
    S.pending = nil
  end
  if S.det then blit(view,S.det) end
  if S.pending and S.pending.painted>0 then blit(view,S.pending) end
end

return M
